// CI 兜底自动报障：任何测试/检查 job 失败且没有生成详细报障时，创建一条通用
// CI 失败任务到 /api/bug-reports/ci。凭据与测试报告上传同口径（ARTIFACT_TOKEN）。
// 未配置服务端或凭据、已有详细报障（marker 存在）时静默跳过，永不阻塞构建。
import fs from 'node:fs';
import { execFileSync } from 'node:child_process';

function argValue(name) {
  const index = process.argv.indexOf(`--${name}`);
  if (index < 0 || index + 1 >= process.argv.length) {
    return '';
  }
  return process.argv[index + 1];
}

const suite = argValue('suite') || 'ci';
const command = argValue('command') || 'CI';
const marker = argValue('marker');
const server = (process.env.DOBUILDER_SERVER_URL || '').trim().replace(/\/+$/, '');
const token = (process.env.ARTIFACT_TOKEN || '').trim();

if (!server || !token) {
  console.log('跳过 CI 失败自动报障：未配置 DOBUILDER_SERVER_URL 或 ARTIFACT_TOKEN');
  process.exit(0);
}
if (marker && fs.existsSync(marker)) {
  console.log('已存在详细报障，跳过 CI 兜底报障');
  process.exit(0);
}

function git(args) {
  try {
    return execFileSync('git', args, {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
  } catch {
    return '';
  }
}

const repository = (process.env.GITHUB_REPOSITORY || '').trim();
const branch = (
  process.env.GITHUB_HEAD_REF ||
  process.env.GITHUB_REF_NAME ||
  git(['rev-parse', '--abbrev-ref', 'HEAD'])
).trim();
const rawSha = (process.env.GITHUB_SHA || git(['rev-parse', 'HEAD'])).trim();
const commitSha = /^[0-9a-fA-F]{7,40}$/.test(rawSha) ? rawSha.toLowerCase() : '';
const runId = (process.env.GITHUB_RUN_ID || 'local').trim();
const runUrl =
  process.env.GITHUB_SERVER_URL && repository && process.env.GITHUB_RUN_ID
    ? `${process.env.GITHUB_SERVER_URL}/${repository}/actions/runs/${process.env.GITHUB_RUN_ID}`
    : '';

const payload = {
  appId: 'lgroup-desktop',
  platform: 'ci',
  repository,
  branch,
  commitSha,
  workflowRunId: runId,
  runUrl,
  suite,
  command,
  summary: {
    success: false,
    total: 0,
    passed: 0,
    failed: 0,
    errors: 0,
    skipped: 0,
    durationMs: 0,
    warnings: [`CI job「${suite}」失败（${command}），详见运行日志：${runUrl || '本地运行'}`],
    failedCases: [],
  },
};

try {
  const response = await fetch(`${server}/api/bug-reports/ci`, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${token}`,
      'content-type': 'application/json; charset=utf-8',
    },
    body: JSON.stringify(payload),
    signal: AbortSignal.timeout(30_000),
  });
  const text = await response.text();
  if (!response.ok) {
    console.warn(`CI 失败自动报障上传失败（不阻塞构建）：HTTP ${response.status} ${text.slice(0, 300)}`);
    process.exit(0);
  }
  const data = JSON.parse(text);
  const note = data.duplicate === true ? '（重复失败，复用已有任务）' : '';
  console.log(`CI 失败已自动报障：suite=${suite} id=${data.id || ''}${note}`);
} catch (error) {
  console.warn(`CI 失败自动报障上传异常（不阻塞构建）：${error?.message || error}`);
}
process.exit(0);
