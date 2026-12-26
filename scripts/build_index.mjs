#!/usr/bin/env node
// GitHub 插件市场 · curated 索引生成器（零依赖，Node 22+）
// 用法：node scripts/build_index.mjs [--no-registry] [--no-repos] [--registry-max-pages N] [--token-env NAME] [--out DIR] [--max-repos N]

import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFile } from 'node:child_process';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '..');
const UA = 'github-plugin-market-indexer (+https://github.com/)';

const args = parseArgs(process.argv.slice(2));
const sources = JSON.parse(await fs.readFile(path.join(ROOT, 'index', 'sources.json'), 'utf8'));
const TOKEN = process.env[args['token-env'] || 'GITHUB_TOKEN'] || '';
const OUT_DIR = path.resolve(ROOT, args.out || 'index');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function parseArgs(argv) {
  const o = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) continue;
    const k = a.slice(2);
    if (k.startsWith('no-')) { o[k] = true; continue; }
    const next = argv[i + 1];
    if (next === undefined || next.startsWith('--')) o[k] = true;
    else { o[k] = next; i++; }
  }
  return o;
}

function ghHeaders(extra = {}) {
  const h = { 'User-Agent': UA, Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28', ...extra };
  if (TOKEN) h.Authorization = `Bearer ${TOKEN}`;
  return h;
}

async function ghJson(url, { retries = 5 } = {}) {
  for (let attempt = 0; attempt <= retries; attempt++) {
    let res;
    try {
      res = await fetch(url, { headers: ghHeaders() });
    } catch (e) {
      if (attempt < retries) { await sleep(2000 * (attempt + 1)); continue; }
      throw new Error(`network error ${url}: ${e.message}`);
    }
    if (res.ok) return await res.json();
    const remaining = res.headers.get('x-ratelimit-remaining');
    const resetMs = Number(res.headers.get('x-ratelimit-reset') || 0) * 1000;
    const retryAfterMs = Number(res.headers.get('retry-after') || 0) * 1000;
    if ((res.status === 403 || res.status === 429) && attempt < retries) {
      const wait = retryAfterMs || (resetMs ? Math.max(2000, resetMs - Date.now()) : 5000 * (attempt + 1));
      console.error(`  [rate] ${res.status} remaining=${remaining} waiting ${Math.round(Math.min(wait, 70000) / 1000)}s`);
      await sleep(Math.min(wait + 500, 70000));
      continue;
    }
    const body = (await res.text()).slice(0, 200);
    throw new Error(`GitHub ${res.status} ${url}: ${body}`);
  }
}

// raw 文件读取：fetch 失败时退回 curl（部分网络对 raw 域名偶发断连）
function curlText(url, timeoutMs) {
  return new Promise((resolve) => {
    execFile('curl', ['-fsSL', '--max-time', String(Math.ceil(timeoutMs / 1000)), '-A', UA, url], { maxBuffer: 8 * 1024 * 1024 }, (err, stdout) => {
      resolve(err ? null : stdout);
    });
  });
}

async function rawText(fullName, file) {
  const url = `https://raw.githubusercontent.com/${fullName}/HEAD/${file}`;
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), sources.limits.rawTimeoutMs);
      const res = await fetch(url, { headers: { 'User-Agent': UA }, signal: ctrl.signal });
      clearTimeout(timer);
      if (res.status === 404) return null;
      if (res.ok) return await res.text();
    } catch { /* fallthrough to curl */ }
    const alt = await curlText(url, sources.limits.rawTimeoutMs);
    if (alt !== null) return alt;
  }
  return null;
}

async function mapLimit(items, limit, worker) {
  let i = 0;
  const runners = Array.from({ length: Math.min(Math.max(limit, 1), items.length) }, async () => {
    while (i < items.length) {
      const idx = i++;
      try { await worker(items[idx], idx); } catch (e) { console.error('worker err', e.message); }
    }
  });
  await Promise.all(runners);
}

// ---------- 解析工具 ----------
function tokenize(cmd) {
  const out = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m;
  while ((m = re.exec(cmd))) out.push(m[1] ?? m[2] ?? m[3]);
  return out;
}

// 明显不是「MCP 服务器启动命令」的包名 / 子命令
const CMD_SKIP_PKG = /^(skills|degit|yo|ccusage|create-[\w-]+|@anthropic-ai\/claude-code|@modelcontextprotocol\/inspector)(@.*)?$/;
const CMD_SKIP_WORD = /\b(tsc|eslint|prettier|vitest|jest|tsx|nodemon|vite)\b/;

function ensureNpxYes(command, args) {
  if (command !== 'npx') return args;
  if (args.includes('-y') || args.includes('--yes')) return args;
  const first = args.find((a) => !a.startsWith('-'));
  if (first && !/^(\.|\/|[a-zA-Z]:)/.test(first) && !first.startsWith('@modelcontextprotocol/inspector')) return ['-y', ...args];
  return args;
}

function extractCommands(readme, pkgText) {
  const found = [];
  if (readme) {
    const blocks = [...readme.matchAll(/```[a-zA-Z0-9_-]*\r?\n([\s\S]*?)```/g)].map((m) => m[1]);
    const lines = blocks.flatMap((b) => b.split(/\r?\n/)).map((l) => l.trim()).filter(Boolean);
    for (const line of lines) {
      // 跳过带 shell 注释的行（如 `npx xxx # web UI`）与多命令拼接行
      if (/\s#/.test(line) || line.startsWith('#') || /[;&|]{1,2}\s*\S/.test(line.replace(/https?:\/\//g, ''))) continue;
      if (/^npx\s+/.test(line) || /^pnpm\s+dlx\s+/.test(line)) {
        const t = tokenize(line.replace(/^pnpm\s+dlx\s+/, 'npx '));
        found.push({ registryType: 'npm', command: 'npx', args: t.slice(1) });
      } else if (/^uvx\s+/.test(line) || /^pipx\s+run\s+/.test(line)) {
        const t = tokenize(line.replace(/^pipx\s+run\s+/, 'uvx '));
        found.push({ registryType: 'pypi', command: 'uvx', args: t.slice(1) });
      } else if (/^docker\s+run\s+/.test(line)) {
        const t = tokenize(line);
        found.push({ registryType: 'oci', command: 'docker', args: t.slice(1) });
      }
    }
  }
  if (found.length === 0 && pkgText) {
    try {
      const p = JSON.parse(pkgText);
      if (p.bin && p.name) found.push({ registryType: 'npm', command: 'npx', args: ['-y', p.name] });
    } catch { /* ignore */ }
  }
  const seen = new Set();
  const filtered = [];
  for (const f of found) {
    let args = f.args.filter((a) => a && !a.startsWith('#') && !/^<.*>$/.test(a));
    const pkg = args.find((a) => !a.startsWith('-'));
    if (!pkg) continue;
    if (CMD_SKIP_PKG.test(pkg)) continue;
    // 安装器/维护类子命令（setup、init、onboard、doctor、update、skills …）不是服务器启动命令
    if (args.some((a) => /^(install|install-addon|add|remove|upgrade|update|init|create|setup|onboard|doctor|login|logout|auth|skills|configure)$/i.test(a))) continue;
    // docker：只认交互式（-i / stdio）的 MCP 容器，跳过 -d 常驻服务 / web 应用
    if (f.command === 'docker') {
      const hasI = args.some((a) => a === '-i' || a === '--interactive' || a === 'stdio');
      if (!hasI || args.some((a) => a === '-d' || a === '--detach')) continue;
    }
    let joined = `${f.command} ${args.join(' ')}`;
    if (CMD_SKIP_WORD.test(joined)) continue;
    // 去掉引号内残留的占位符
    if (args.some((a) => /[<>{}]/.test(a) && !a.startsWith('@'))) continue;
    args = ensureNpxYes(f.command, args);
    joined = `${f.command} ${args.join(' ')}`;
    if (seen.has(joined)) continue;
    seen.add(joined);
    filtered.push({ registryType: f.registryType, command: f.command, args });
  }
  // 只保留看起来是 MCP 的命令（包名/参数里带 mcp 或 modelcontextprotocol），最多 2 条
  const mcpish = filtered.filter((f) => /mcp|modelcontextprotocol/i.test(`${f.command} ${f.args.join(' ')}`));
  return mcpish.slice(0, 2);
}

// 只认「像 MCP 端点」的 URL，避免把文档站链接（docs.xxx/mcp）当成服务地址
function extractRemoteUrl(text) {
  if (!text) return null;
  const re = /https?:\/\/[^\s"'`<>)\]]+\/mcp\/?(?=["'\s`<>)\]]|$)/gi;
  for (const m of text.matchAll(re)) {
    const u = m[0].replace(/\/$/, '');
    if (/[?#=]/.test(u)) continue; // 带 query / fragment 的链接不是干净的 MCP 端点
    let host = '';
    try { host = new URL(u).hostname.toLowerCase(); } catch { continue; }
    if (/(^|\.)(docs?|documentation|wiki|help|blog|guide|guides)\./.test(host)) continue;
    if (host === 'github.com' || host.endsWith('.github.com') || host.endsWith('githubusercontent.com')) continue;
    if (host === 'modelcontextprotocol.io' || host.endsWith('.modelcontextprotocol.io')) continue;
    if (/(^|\.)(pypi\.org|npmjs\.com|npms\.io|crates\.io|central\.sonatype\.com|huggingface\.co|shields\.io|github\.io|reddit\.com|twitter\.com|x\.com|youtube\.com|youtu\.be|medium\.com|dev\.to|stackoverflow\.com|discord\.gg|discord\.com|linkedin\.com|wikipedia\.org|awesome\.re|producthunt\.com|codecov\.io|coveralls\.io|codacy\.com|sonarcloud\.io|scorecard\.dev)$/.test(host)) continue;
    if (/example\.(com|org)|^localhost$|^127\.|your-?domain|your-?server|yourhost/i.test(host)) continue;
    const path = u.slice(u.indexOf(host) + host.length).toLowerCase();
    if (/\/(docs?|documentation|wiki|blog|guides?|configuration|reference|cli|changelog|releases?|issues?|blob|tree|project|artifact|package|packages|r|u|user|users|org|company|status|servers|server|listings|directory)\//.test(path)) continue;
    if (/\/(docs?|documentation|wiki|blog|guides?|configuration|reference|project|artifact|package|r)$/.test(path)) continue;
    return u;
  }
  return null;
}

// 把 mcp.json 里带 ${PLUGIN_DATA} / ${CLAUDE_PLUGIN_ROOT} 占位符的参数清洗成可直接运行的命令
function cleanPlaceholderArgs(args) {
  const out = [];
  for (const raw of args || []) {
    const a = String(raw);
    if (/^\$\{[A-Za-z0-9_]+\}$/.test(a) || /^%[A-Za-z0-9_]+%$/.test(a) || /^<[^>]+>$/.test(a)) {
      if (out.length && /^--(prefix|dir|cache|cwd|root|data-dir)$/i.test(out[out.length - 1])) out.pop();
      continue;
    }
    if (/\$\{[A-Za-z0-9_]+\}|%[A-Za-z0-9_]+%/.test(a)) continue;
    out.push(a);
  }
  return out;
}

function installFromMcpJson(mcpJson) {
  try {
    const mj = JSON.parse(mcpJson);
    const servers = mj.mcpServers || mj.servers || {};
    for (const key of Object.keys(servers)) {
      const s = servers[key] || {};
      if (s.url && /^https?:\/\//.test(String(s.url)) && !/\$\{/.test(String(s.url))) {
        return { kind: 'mcp-http', remote_url: String(s.url), transport: s.type || 'streamable-http' };
      }
      if (s.command && !/\$\{|%[A-Z_]+%/.test(String(s.command))) {
        const args = ensureNpxYes(String(s.command), cleanPlaceholderArgs(s.args));
        return { kind: 'mcp-stdio', command: String(s.command), args, registry_type: 'mcp.json' };
      }
    }
  } catch { /* ignore */ }
  return null;
}

const ENV_DENY = new Set([
  'README', 'API', 'URL', 'HTTP', 'HTTPS', 'JSON', 'MCP', 'STDIO', 'SSE', 'MIT', 'TODO', 'NOTE', 'CLI', 'SDK',
  'NODE', 'PATH', 'LLM', 'REST', 'YAML', 'HTML', 'CSS', 'UUID', 'OAUTH', 'CORS', 'TLS', 'SSL', 'DNS',
  'IDE', 'OS', 'UI', 'AI', 'ENV', 'PID', 'CPU', 'RAM', 'SSH', 'GIT', 'PR', 'CI', 'CD', 'WSL', 'MAC', 'WINDOWS',
  'LINUX', 'DOCKER', 'PYTHON', 'TYPESCRIPT', 'JAVASCRIPT', 'JAVA', 'RUST', 'GO', 'SQL', 'CSV', 'PDF', 'PNG', 'JPG'
]);

function extractEnvHints(readme) {
  if (!readme) return [];
  const counts = new Map();
  const re = /\b([A-Z][A-Z0-9_]{3,40})\b/g;
  let m;
  while ((m = re.exec(readme))) {
    const name = m[1];
    if (ENV_DENY.has(name)) continue;
    const looksLikeEnv = /_/.test(name) && /(KEY|TOKEN|SECRET|ID|URL|URI|HOST|PORT|PATH|DIR|PASSWORD|PASS|USER|NAME|ENDPOINT|REGION|ENV|DSN)$/.test(name);
    if (!looksLikeEnv) continue;
    counts.set(name, (counts.get(name) || 0) + 1);
  }
  return [...counts.entries()].sort((a, b) => b[1] - a[1]).slice(0, 6).map(([n]) => n);
}

function parseFrontmatter(md) {
  if (!md) return {};
  const m = md.match(/^---\r?\n([\s\S]*?)\r?\n---/);
  if (!m) return {};
  const out = {};
  for (const line of m[1].split(/\r?\n/)) {
    const kv = line.match(/^([A-Za-z0-9_-]+):\s*(.*)$/);
    if (kv) out[kv[1]] = kv[2].replace(/^["']|["']$/g, '').trim();
  }
  return out;
}

function parseRepoFullName(url) {
  if (!url) return null;
  const m = String(url).match(/github\.com[/:]([^/\s]+)\/([^/\s#?]+)/i);
  if (!m) return null;
  return `${m[1]}/${m[2].replace(/\.git$/, '')}`;
}

function scoreEntry(e, cfg) {
  const t = cfg.trust;
  let score = 0;
  if (e.official) score += t.official;
  const stars = e.stars || 0;
  for (const tier of t.stars) { if (stars >= tier.min) { score += tier.score; break; } }
  const pushed = e.pushed_at ? Date.parse(e.pushed_at) : 0;
  if (pushed) {
    const days = (Date.now() - pushed) / 86400000;
    if (days <= t.recentPushDays) score += t.recentPushScore;
    else if (days <= t.stalePushDays) score += t.stalePushScore;
  }
  if (e.license) score += t.license;
  if (e.install && e.install.kind && e.install.kind !== 'reference') score += t.installHint;
  return Math.max(0, Math.min(100, score));
}

function tierOf(score, cfg) {
  for (const tier of cfg.trust.tiers) if (score >= tier.min) return tier;
  return cfg.trust.tiers[cfg.trust.tiers.length - 1];
}

// ---------- 1. GitHub 仓库检索 ----------
const repoEntries = new Map();
const officialSet = new Set((sources.officialOwners || []).map((s) => s.toLowerCase()));

async function collectGitHubRepos() {
  if (args['no-repos']) return;
  const perPage = sources.github.perPage || 100;
  let calls = 0;
  for (const q of sources.queries) {
    const pages = Math.min(q.pages || 1, 10);
    for (let p = 1; p <= pages; p++) {
      const url = `https://api.github.com/search/repositories?q=${encodeURIComponent(q.q)}&sort=${sources.github.sort}&order=desc&per_page=${perPage}&page=${p}`;
      let data;
      try { data = await ghJson(url); } catch (e) { console.error(`  [search] ${q.q} p${p} failed: ${e.message}`); break; }
      const items = data.items || [];
      for (const r of items) {
        if (repoEntries.has(r.full_name)) continue;
        if ((sources.blocklist || []).includes(r.full_name.toLowerCase())) continue;
        repoEntries.set(r.full_name, {
          id: r.full_name.toLowerCase(),
          full_name: r.full_name,
          name: r.name,
          owner: r.owner?.login || r.full_name.split('/')[0],
          url: r.html_url,
          description: r.description || '',
          stars: r.stargazers_count ?? 0,
          forks: r.forks_count ?? 0,
          pushed_at: r.pushed_at || null,
          created_at: r.created_at || null,
          license: r.license?.spdx_id && r.license.spdx_id !== 'NOASSERTION' ? r.license.spdx_id : '',
          archived: !!r.archived,
          topics: r.topics || [],
          language: r.language || '',
          homepage: r.homepage || '',
          official: officialSet.has((r.owner?.login || '').toLowerCase()),
          sources: ['github'],
          install: { kind: 'reference' }
        });
      }
      calls++;
      console.error(`  [search] ${q.q} page ${p}: got ${items.length}, total so far ${repoEntries.size}`);
      if (items.length < perPage) break;
      if (!TOKEN && sources.github.searchSleepMs) await sleep(sources.github.searchSleepMs);
    }
  }
  if (args['max-repos']) {
    const keep = new Set([...repoEntries.keys()].slice(0, Number(args['max-repos'])));
    for (const k of [...repoEntries.keys()]) if (!keep.has(k)) repoEntries.delete(k);
  }
  console.error(`  [search] done: ${repoEntries.size} unique repos from ${calls} search calls`);
}

// ---------- 2. 每个仓库探测安装方式（raw 文件，不走 API 配额） ----------
async function probeRepo(entry) {
  const readme = (await rawText(entry.full_name, 'README.md')) ?? (await rawText(entry.full_name, 'readme.md')) ?? (await rawText(entry.full_name, 'README.markdown'));
  const skillMd = await rawText(entry.full_name, 'SKILL.md');
  const pkgText = await rawText(entry.full_name, 'package.json');
  const pluginJson = await rawText(entry.full_name, 'plugin.json');
  const mcpJson = await rawText(entry.full_name, 'mcp.json');

  const hay = `${entry.name} ${entry.description || ''} ${(entry.topics || []).join(' ')}`;
  const mcpRelated = /\bmcp\b|model[- ]context[- ]protocol|modelcontextprotocol/i.test(hay);

  const install = { kind: 'reference' };
  if (skillMd) {
    const fm = parseFrontmatter(skillMd);
    install.kind = 'skill';
    install.skill_name = fm.name || entry.name;
    if (fm.description && !entry.description) entry.description = fm.description.slice(0, 240);
  } else if (pluginJson && mcpJson) {
    let isDoubao = false;
    try { isDoubao = !!JSON.parse(pluginJson).extensions?.['com.doubao']; } catch { /* ignore */ }
    if (isDoubao) {
      install.kind = 'doubao-plugin';
      install.has_doubao_ext = true;
    } else {
      // 通用 agent 插件包（plugin.json + mcp.json）：按 mcp.json 里声明的 server 来装
      const fromMcp = installFromMcpJson(mcpJson);
      if (fromMcp) Object.assign(install, fromMcp);
      else install.kind = 'reference';
    }
  } else {
    let done = false;
    if (mcpRelated) {
      const remote = extractRemoteUrl(readme);
      if (remote && remote !== entry.homepage) {
        install.kind = 'mcp-http';
        install.remote_url = remote;
        done = true;
      }
      if (!done) {
        const cmds = extractCommands(readme, pkgText);
        if (cmds.length) {
          install.kind = 'mcp-stdio';
          install.command = cmds[0].command;
          install.args = cmds[0].args;
          install.registry_type = cmds[0].registryType;
          if (cmds[1]) install.alt = cmds[1];
          done = true;
        }
      }
    }
  }
  const env = extractEnvHints(readme);
  if (env.length) install.env_hint = env;
  if (readme && /(curl|wget)[^\n]{0,120}\|\s*(ba)?sh\b/.test(readme)) install.readme_flags = ['curl_pipe_sh'];
  entry.install = install;
}

// ---------- 3. 官方 MCP Registry ----------
async function collectRegistry() {
  if (args['no-registry'] || sources.registry?.enabled === false) return [];
  const maxPages = Number(args['registry-max-pages'] || sources.registry.maxPages || 60);
  const servers = [];
  let cursor = null;
  for (let p = 0; p < maxPages; p++) {
    const u = new URL(sources.registry.url);
    u.searchParams.set('version', 'latest');
    u.searchParams.set('limit', '100');
    if (cursor) u.searchParams.set('cursor', cursor);
    let j;
    try {
      const res = await fetch(u, { headers: { 'User-Agent': UA, Accept: 'application/json' } });
      if (!res.ok) { console.error(`  [registry] page ${p} HTTP ${res.status}`); break; }
      j = await res.json();
    } catch (e) { console.error(`  [registry] page ${p} error: ${e.message}`); break; }
    for (const item of j.servers || []) servers.push(item.server || item);
    cursor = j.metadata?.nextCursor || null;
    console.error(`  [registry] page ${p + 1}: +${(j.servers || []).length} (total ${servers.length})`);
    if (!cursor) break;
    if (sources.registry.pageDelayMs) await sleep(sources.registry.pageDelayMs);
  }
  return servers;
}

function installFromRegistry(server) {
  const install = { kind: 'reference' };
  const remotes = Array.isArray(server.remotes) ? server.remotes : [];
  const remote = remotes.find((r) => /streamable-http|http|sse/i.test(r.type || '')) || remotes[0];
  if (remote && remote.url) {
    install.kind = 'mcp-http';
    install.remote_url = remote.url;
    install.transport = remote.type || 'streamable-http';
    return install;
  }
  const pkgs = Array.isArray(server.packages) ? server.packages : [];
  const pkg = pkgs[0];
  if (pkg) {
    install.kind = 'mcp-stdio';
    install.registry_type = pkg.registryType || pkg.registry_type || 'npm';
    install.package = pkg.identifier || pkg.name || '';
    const envNames = (pkg.environmentVariables || pkg.environment_variables || []).map((v) => v.name).filter(Boolean);
    if (envNames.length) install.env_hint = envNames;
    if (install.registry_type === 'npm') { install.command = 'npx'; install.args = ['-y', install.package]; }
    else if (install.registry_type === 'pypi') { install.command = 'uvx'; install.args = [install.package]; }
    else if (install.registry_type === 'oci') { install.command = 'docker'; install.args = ['run', '-i', '--rm', install.package]; }
    else { install.kind = 'reference'; }
  }
  return install;
}

function mergeRegistry(servers) {
  let merged = 0, added = 0;
  const byLower = new Map();
  for (const [k, v] of repoEntries) byLower.set(k.toLowerCase(), v);
  for (const s of servers) {
    if (!s || !s.name) continue;
    const fn = parseRepoFullName(s.repository?.url);
    const existing = fn ? byLower.get(fn.toLowerCase()) : null;
    const regData = {
      name: s.name,
      version: s.version || '',
      title: s.title || '',
      remotes: Array.isArray(s.remotes) ? s.remotes.map((r) => ({ type: r.type, url: r.url })) : [],
      packages: Array.isArray(s.packages) ? s.packages.map((p) => ({ registryType: p.registryType, identifier: p.identifier, version: p.version })) : []
    };
    const regInstall = installFromRegistry(s);
    if (existing) {
      if (!existing.sources.includes('registry')) existing.sources.push('registry');
      existing.registry = regData;
      if (regInstall.kind !== 'reference') {
        // 保留 README 抓到的环境变量提示与风险标记
        if (!regInstall.env_hint?.length && existing.install?.env_hint?.length) regInstall.env_hint = existing.install.env_hint;
        if (existing.install?.readme_flags?.length) regInstall.readme_flags = existing.install.readme_flags;
        existing.install = regInstall;
      }
      merged++;
    } else if (regInstall.kind !== 'reference') {
      const owner = fn ? fn.split('/')[0] : (s.name.includes('/') ? s.name.split('/')[0].replace(/^[^.]+\./, '') : s.name);
      const short = fn ? fn.split('/')[1] : s.name.split('/').pop();
      const id = (fn || s.name).toLowerCase();
      if (repoEntries.has(id)) continue;
      repoEntries.set(id, {
        id,
        full_name: fn || s.name,
        name: s.title || short || s.name,
        owner,
        url: s.repository?.url || s.websiteUrl || 'https://registry.modelcontextprotocol.io/',
        description: s.description || '',
        stars: null,
        forks: null,
        pushed_at: null,
        created_at: null,
        license: '',
        archived: false,
        topics: ['mcp-server'],
        language: '',
        homepage: s.websiteUrl || '',
        official: officialSet.has((fn ? owner : '').toLowerCase()),
        sources: ['registry'],
        registry: regData,
        install: regInstall
      });
      added++;
    }
  }
  console.error(`  [registry] merged into repos: ${merged}, new registry-only entries: ${added}`);
  return { merged, added, total: servers.length };
}

// ---------- main ----------
console.error('1) GitHub search…');
await collectGitHubRepos();

console.error('2) Raw file probing (README/SKILL.md/package.json/plugin.json/mcp.json)…');
const probeList = [...repoEntries.values()];
let probed = 0;
await mapLimit(probeList, sources.limits.rawConcurrency || 8, async (e) => {
  await probeRepo(e);
  probed++;
  if (probed % 100 === 0) console.error(`  [probe] ${probed}/${probeList.length}`);
});
console.error(`  [probe] done ${probed}/${probeList.length}`);

console.error('3) Official MCP Registry…');
const servers = await collectRegistry();
const regStats = mergeRegistry(servers);

console.error('4) Scoring & writing…');
const entries = [...repoEntries.values()].map((e) => {
  const score = scoreEntry(e, sources);
  const tier = tierOf(score, sources);
  const out = { ...e, trust_score: score, trust_tier: tier.name, trust_label: tier.label };
  if (out.install && Array.isArray(out.install.env_hint) && out.install.env_hint.length === 0) delete out.install.env_hint;
  if (out.install && Array.isArray(out.install.readme_flags) && out.install.readme_flags.length === 0) delete out.install.readme_flags;
  return out;
});
entries.sort((a, b) => (b.trust_score - a.trust_score) || ((b.stars ?? -1) - (a.stars ?? -1)) || a.full_name.localeCompare(b.full_name));
entries.forEach((e, i) => { e.rank = i + 1; });

const byKind = {}, byTier = {};
for (const e of entries) {
  const k = e.install?.kind || 'reference';
  byKind[k] = (byKind[k] || 0) + 1;
  byTier[e.trust_tier] = (byTier[e.trust_tier] || 0) + 1;
}

const index = {
  schemaVersion: 1,
  generated_at: new Date().toISOString(),
  name: 'GitHub 插件市场 · curated 索引',
  disclaimer: '收录内容来自 GitHub 与官方 MCP Registry 的公开元数据；可安装性由确定性规则判定，不代表安全审查或推荐。',
  stats: { total: entries.length, byKind, byTier, official: entries.filter((e) => e.official).length, registry_servers: regStats.total },
  entries
};

await fs.mkdir(OUT_DIR, { recursive: true });
await fs.writeFile(path.join(OUT_DIR, 'plugins.json'), JSON.stringify(index), 'utf8');
await fs.writeFile(path.join(OUT_DIR, 'stats.json'), JSON.stringify({ generated_at: index.generated_at, stats: index.stats }, null, 2), 'utf8');
console.error(`Done. entries=${entries.length} kinds=${JSON.stringify(byKind)} tiers=${JSON.stringify(byTier)}`);