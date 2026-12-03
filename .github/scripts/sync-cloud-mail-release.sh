#!/usr/bin/env bash
set -euo pipefail

upstream=maillab/cloud-mail
repository=TX104/cloud-mail
version_file=.cloud-mail-upstream-version
wrangler_file=mail-worker/wrangler.toml
current=$(cat "$version_file")
release=$(gh api "repos/$upstream/releases/latest" --jq 'select(.draft == false and .prerelease == false) | .tag_name')

if [[ ! "$current" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ || ! "$release" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo '版本号须为正式发布的 vMAJOR.MINOR.PATCH 格式。' >&2
  exit 1
fi

if [[ "$release" == "$current" || "$(printf '%s\n' "$current" "$release" | sort -V | tail -1)" == "$current" ]]; then
  echo "当前已合入 ${current}，上游最新正式版本为 ${release}。"
  exit 0
fi

branch="automation/cloud-mail-$release"
existing_pr=$(gh api -X GET "repos/$repository/pulls" -f "head=TX104:$branch" -f base=main -f state=all --jq '.[0].html_url // empty')
if [[ -n "$existing_pr" ]]; then
  echo "该版本已有升级 PR：$existing_pr"
  exit 0
fi

git fetch --no-tags "https://github.com/$upstream.git" \
  "refs/tags/$current:refs/cloud-mail/base" \
  "refs/tags/$release:refs/cloud-mail/release"
git merge-base --is-ancestor refs/cloud-mail/base refs/cloud-mail/release

if ! git diff --binary refs/cloud-mail/base refs/cloud-mail/release -- . ':(exclude).github/workflows/**' |
  git apply --allow-empty --3way --index; then
  echo '上游改动与 fork 冲突，需手动合并。' >&2
  git status --short
  exit 1
fi

python3 - "$wrangler_file" <<'PY'
import pathlib
import subprocess
import sys
import tomllib

path = sys.argv[1]
old = tomllib.loads(subprocess.check_output(["git", "show", f"HEAD:{path}"], text=True))
new = tomllib.loads(pathlib.Path(path).read_text(encoding="utf-8"))
for key in ("name", "keep_vars", "d1_databases", "kv_namespaces"):
    if new.get(key) != old[key]:
        sys.exit(f"生产 Wrangler 配置的 {key} 有变化，请手动核对。")
PY

printf '%s\n' "$release" > "$version_file"
git add -- "$version_file"
git diff --cached --check
git -c user.name='github-actions[bot]' \
  -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
  commit -m "升级 Cloud Mail 至 $release"

gh auth setup-git --hostname github.com
if git ls-remote --exit-code origin "refs/heads/$branch" >/dev/null; then
  git fetch --no-tags origin "refs/heads/$branch:refs/cloud-mail/pending"
  if ! git diff --quiet refs/cloud-mail/pending HEAD; then
    echo "已有升级分支 ${branch}，内容与本次生成结果不同，请手动检查。" >&2
    exit 1
  fi
else
  git push origin "HEAD:refs/heads/$branch"
fi

workflow_note=
if ! git diff --quiet refs/cloud-mail/base refs/cloud-mail/release -- .github/workflows; then
  workflow_note='上游此次也更新了 GitHub 工作流。此 PR 保留 fork 的现有工作流，相关上游变化请在版本比较中查看。'
fi

gh pr create --repo "$repository" --base main --head "$branch" \
  --title "升级 Cloud Mail 至 $release" --body-file - <<EOF
将 Cloud Mail 从 $current 升到 ${release}。

- 已校验 Worker 名称、运行时变量保留设置以及现有 D1 和 KV 绑定。
- 合入 main 后，Cloudflare Workers Builds 会发布到生产并执行官方 D1 更新。
- [发布说明](https://github.com/$upstream/releases/tag/$release)
- [版本比较](https://github.com/$upstream/compare/$current...$release)

$workflow_note
EOF
