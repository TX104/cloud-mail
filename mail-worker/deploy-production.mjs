import { spawnSync } from 'node:child_process';
import { setTimeout } from 'node:timers/promises';

const { CLOUD_MAIL_INIT_SECRET: secret, ...deployEnvironment } = process.env;
if (!secret || !process.argv[2]) {
  console.error('缺少生产邮箱地址或 CLOUD_MAIL_INIT_SECRET 构建密钥。');
  process.exit(1);
}

const origin = new URL(process.argv[2]);
if (origin.protocol !== 'https:' || origin.href !== origin.origin + '/') {
  console.error('生产邮箱地址必须是 HTTPS 站点根地址。');
  process.exit(1);
}

const deploy = spawnSync('npx', ['wrangler', 'deploy'], {
  env: deployEnvironment,
  stdio: 'inherit',
});
if (deploy.status !== 0) {
  process.exit(deploy.status ?? 1);
}

// 等待新 Worker 开始接收请求，再运行上游数据库初始化。
await setTimeout(15_000);
const init = new URL('/api/init/' + encodeURIComponent(secret), origin);
try {
  const response = await fetch(init, {
    cache: 'no-store',
    redirect: 'error',
    signal: AbortSignal.timeout(60_000),
  });
  if (response.ok && (await response.text()).trim() === 'success') {
    console.log('Cloud Mail D1 更新成功。');
  } else {
    console.error(`Cloud Mail D1 更新未返回 success（HTTP ${response.status}）。Worker 已发布。`);
    process.exitCode = 1;
  }
} catch {
  console.error('Cloud Mail D1 更新请求失败。Worker 已发布。');
  process.exitCode = 1;
}
