import { existsSync } from 'node:fs';
import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { bundle } from './build-webkit.js';

const defaultRoot = fileURLToPath(new URL('../', import.meta.url));

/** Strip // and /* *\/ comments while preserving quoted strings and line structure. */
export function stripComments(source) {
  let out = '';
  let i = 0;
  while (i < source.length) {
    const ch = source[i];
    const next = source[i + 1];
    if (ch === '"' || ch === "'" || ch === '`') {
      const quote = ch;
      out += ch;
      i += 1;
      while (i < source.length) {
        const c = source[i];
        out += c;
        if (c === '\\' && i + 1 < source.length) {
          out += source[i + 1];
          i += 2;
          continue;
        }
        i += 1;
        if (c === quote) break;
      }
      continue;
    }
    if (ch === '/' && next === '/') {
      while (i < source.length && source[i] !== '\n') i += 1;
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < source.length && !(source[i] === '*' && source[i + 1] === '/')) {
        if (source[i] === '\n') out += '\n';
        i += 1;
      }
      i += 2;
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

async function listFiles(dir, ext) {
  const entries = await readdir(dir, { withFileTypes: true });
  const files = [];
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) files.push(...(await listFiles(full, ext)));
    else if (!ext || entry.name.endsWith(ext)) files.push(full);
  }
  return files.sort();
}

function plistString(xml, key) {
  const match = new RegExp(`<key>${key}</key>\\s*<string>([^<]*)</string>`, 'u').exec(xml);
  return match?.[1] ?? null;
}

function plistBool(xml, key) {
  const match = new RegExp(`<key>${key}</key>\\s*<(true|false)\\s*/>`, 'u').exec(xml);
  return match ? match[1] === 'true' : null;
}

export async function checkInvariants(root = defaultRoot) {
  const errors = [];
  const fail = (rule, detail) => errors.push(`[${rule}] ${detail}`);
  const rel = (p) => path.relative(root, p);

  // 1. Package & dependency boundaries: zero runtime deps, exact-pinned devDeps, ESM.
  const pkg = JSON.parse(await readFile(path.join(root, 'package.json'), 'utf8'));
  const lock = JSON.parse(await readFile(path.join(root, 'package-lock.json'), 'utf8'));
  if (pkg.type !== 'module') fail('pkg.esm', 'package.json must set "type": "module".');
  for (const field of ['dependencies', 'optionalDependencies', 'peerDependencies']) {
    if (pkg[field] && Object.keys(pkg[field]).length > 0)
      fail('pkg.no-runtime-deps', `package.json must not declare ${field}.`);
  }
  for (const [name, version] of Object.entries(pkg.devDependencies ?? {})) {
    if (!/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/u.test(version))
      fail('pkg.locked-deps', `devDependency "${name}" must be exact-pinned, got "${version}".`);
    const lockVersion = lock.packages?.['']?.devDependencies?.[name];
    if (lockVersion !== version)
      fail(
        'pkg.lock-sync',
        `package-lock.json devDependency "${name}" (${lockVersion}) != package.json (${version}).`,
      );
  }
  if (lock.version !== pkg.version)
    fail(
      'pkg.lock-version',
      `package-lock.json version (${lock.version}) != package.json (${pkg.version}).`,
    );

  // 2. Node version & release metadata sync (Info.plist, .nvmrc, Sparkle, THIRD_PARTY_NOTICES.md).
  const nvmrc = (await readFile(path.join(root, '.nvmrc'), 'utf8')).trim();
  const nvmrcMajor = nvmrc.split('.')[0];
  const engineMajor = /^>=(\d+)/u.exec(pkg.engines?.node ?? '')?.[1];
  if (!engineMajor || nvmrcMajor !== engineMajor)
    fail(
      'meta.node-version',
      `.nvmrc (${nvmrc}) major must match package.json engines.node (${pkg.engines?.node}).`,
    );

  const plist = await readFile(path.join(root, 'native/Info.plist'), 'utf8');
  if (plistString(plist, 'CFBundleIdentifier') !== 'io.lesprivilege.add-to-claude')
    fail('plist.bundle-id', 'CFBundleIdentifier must stay io.lesprivilege.add-to-claude.');
  if (plistString(plist, 'CFBundleShortVersionString') !== pkg.version)
    fail(
      'plist.version',
      `Info.plist CFBundleShortVersionString (${plistString(plist, 'CFBundleShortVersionString')}) != package.json (${pkg.version}).`,
    );
  if (plistBool(plist, 'LSUIElement') !== true)
    fail('plist.lsui', 'Info.plist must set LSUIElement = true.');
  if (plistBool(plist, 'LSFileQuarantineEnabled') !== true)
    fail('plist.quarantine', 'Info.plist must set LSFileQuarantineEnabled = true.');
  if (plistBool(plist, 'SUEnableSystemProfiling') !== false)
    fail('plist.no-profiling', 'Info.plist must set SUEnableSystemProfiling = false.');
  const feedUrl = plistString(plist, 'SUFeedURL') ?? '';
  if (!feedUrl.startsWith('https://'))
    fail('plist.feed-https', `SUFeedURL must use https://, got "${feedUrl}".`);
  const pubKey = plistString(plist, 'SUPublicEDKey') ?? '';
  if (!/^[A-Za-z0-9+/=]{40,}$/u.test(pubKey))
    fail('plist.eddsa-key', 'SUPublicEDKey must be a valid EdDSA base64 public key.');

  const sparkleScript = await readFile(path.join(root, 'scripts/fetch-sparkle.sh'), 'utf8');
  const sparkleVersion = /^version="([^"]+)"/mu.exec(sparkleScript)?.[1];
  const notices = await readFile(path.join(root, 'THIRD_PARTY_NOTICES.md'), 'utf8');
  const hasNoticeRow = (name, version) =>
    new RegExp(
      `^\\|[^|\\n]*(?<![A-Za-z0-9_@/-])${name.replace(/[.*+?^${}()|[\]\\]/gu, '\\$&')}(?![A-Za-z0-9_@/-])[^|\\n]*\\|\\s*${version.replace(/\./gu, '\\.')}\\s*\\|`,
      'mu',
    ).test(notices);
  if (!sparkleVersion || !hasNoticeRow('Sparkle', sparkleVersion))
    fail('meta.notices-sparkle', `THIRD_PARTY_NOTICES.md must list Sparkle ${sparkleVersion}.`);
  for (const [name, version] of Object.entries(pkg.devDependencies ?? {})) {
    if (!hasNoticeRow(name, version))
      fail('meta.notices-devdeps', `THIRD_PARTY_NOTICES.md must list ${name} ${version}.`);
  }

  // 3. src/*.js: plain browser ES modules, zero Node/external imports, no active HTML/eval/storage/net.
  const srcFiles = await listFiles(path.join(root, 'src'), '.js');
  const jsForbiddenAll = [
    { re: /\b(?:innerHTML|outerHTML|insertAdjacentHTML)\b/u, msg: 'executable HTML sink' },
    { re: /\bdocument\.write\s*\(/u, msg: 'document.write sink' },
    { re: /\beval\s*\(|\bnew\s+Function\b/u, msg: 'dynamic code execution' },
    {
      re: /\b(?:localStorage|sessionStorage|indexedDB)\b|\bdocument\.cookie\b/u,
      msg: 'persistent browser storage or cookie access',
    },
  ];
  const jsForbiddenNonObserver = [
    {
      re: /\bfetch\s*\(|\bnew\s+(?:XMLHttpRequest|WebSocket)\b|\b(?:window|globalThis)\.(?:XMLHttpRequest|WebSocket)\b|\bsendBeacon\s*\(/u,
      msg: 'network access outside src/page-observer.js',
    },
  ];
  const srcImports = new Map();
  for (const file of srcFiles) {
    const raw = await readFile(file, 'utf8');
    const code = stripComments(raw);
    const name = path.basename(file, '.js');
    const imports = [];
    for (const match of code.matchAll(/^\s*import\b[^;]*?\bfrom\s+['"]([^'"]+)['"]/gmu)) {
      const spec = match[1];
      if (!spec.startsWith('./') || !spec.endsWith('.js'))
        fail('src.esm-only', `${rel(file)} imports non-relative specifier "${spec}".`);
      else imports.push(spec.slice(2, -3));
    }
    srcImports.set(name, imports);
    for (const rule of jsForbiddenAll) {
      if (rule.re.test(code)) fail('src.text-is-data', `${rel(file)} uses forbidden ${rule.msg}.`);
    }
    if (name !== 'page-observer') {
      for (const rule of jsForbiddenNonObserver) {
        if (rule.re.test(code)) fail('src.no-network', `${rel(file)} uses forbidden ${rule.msg}.`);
      }
    }
  }

  // Ensure every src/*.js is wired into build-webkit.js or reachable from page-observer.js.
  const buildWebkit = await readFile(path.join(root, 'scripts/build-webkit.js'), 'utf8');
  const bundled = new Set([...buildWebkit.matchAll(/'([\w-]+)'/gu)].map((m) => m[1]));
  const reachableFromObserver = new Set();
  const stack = ['page-observer'];
  while (stack.length) {
    const cur = stack.pop();
    if (reachableFromObserver.has(cur)) continue;
    reachableFromObserver.add(cur);
    for (const dep of srcImports.get(cur) ?? []) stack.push(dep);
  }
  for (const name of srcImports.keys()) {
    if (!bundled.has(name) && !reachableFromObserver.has(name))
      fail(
        'src.wired',
        `src/${name}.js is neither in scripts/build-webkit.js nor page-observer.js.`,
      );
  }
  try {
    await bundle();
  } catch (error) {
    fail('src.bundle', `scripts/build-webkit.js bundle() failed: ${error.message}`);
  }

  // 4. native/*.swift: never send/execute, never type into terminals, no direct network, module isolation.
  const swiftFiles = await listFiles(path.join(root, 'native'), '.swift');
  const swiftForbiddenAll = [
    {
      re: /\b(?:kVK_Return|kVK_ANSI_KeypadEnter)\b|virtualKey\s*:\s*(?:36|76)\b/u,
      msg: 'Return/Enter key synthesis (app must never send)',
    },
    {
      re: /\b(?:Process\s*\(|NSTask|NSAppleScript|osascript|system\s*\(|popen\s*\()/u,
      msg: 'subprocess or shell execution',
    },
    {
      re: /\b(?:URLSession|NSURLConnection|CFNetwork)\b/u,
      msg: 'direct native network client (no telemetry/own server)',
    },
    { re: /\bloadHTMLString\s*\(/u, msg: 'HTML rendering via loadHTMLString (text is data)' },
  ];
  for (const file of swiftFiles) {
    const base = path.basename(file);
    const code = stripComments(await readFile(file, 'utf8'));
    for (const rule of swiftForbiddenAll) {
      if (rule.re.test(code)) fail('native.boundary', `${rel(file)} uses forbidden ${rule.msg}.`);
    }
    if (base !== 'Updates.swift' && /^\s*import\s+Sparkle\b/mu.test(code))
      fail(
        'native.sparkle-isolation',
        `${rel(file)} must not import Sparkle (only Updates.swift may).`,
      );
    if (base === 'Prepared.swift' && /^\s*import\s+AppKit\b/mu.test(code))
      fail('native.prepared-pure', 'native/Prepared.swift must not import AppKit.');
    if (base !== 'Composer.swift') {
      if (/\bCGEvent\s*\(\s*keyboardEventSource/u.test(code))
        fail('native.no-key-synth', `${rel(file)} must not synthesize keyboard CGEvents.`);
      if (/\bpostToPid\s*\(/u.test(code))
        fail('native.no-post-pid', `${rel(file)} must not call postToPid.`);
    } else {
      for (const match of code.matchAll(
        /CGEvent\s*\(\s*keyboardEventSource[\s\S]{0,120}?virtualKey\s*:\s*(\d+)/gu,
      )) {
        if (match[1] !== '9')
          fail(
            'native.composer-only-paste',
            `Composer.swift synthesizes virtualKey ${match[1]}; only 9 (V) is allowed.`,
          );
      }
    }
    for (const match of code.matchAll(/AXUIElementPerformAction\s*\([^,]+,\s*([^)]+)\)/gu)) {
      if (!/\bkAXRaiseAction\b/u.test(match[1]))
        fail('native.ax-action', `${rel(file)} performs non-raise AX action: ${match[1].trim()}.`);
    }
    if (base === 'Delivery.swift' || base === 'Terminal.swift') {
      if (!code.includes('0o700') || !code.includes('0o600'))
        fail(
          'native.disk-perms',
          `${rel(file)} must enforce 0o700 directory and 0o600 file permissions.`,
        );
    }
  }

  // 5. Icon SVG mechanical grammar.
  const iconFiles = await listFiles(path.join(root, 'native/icons'), '.svg');
  for (const file of iconFiles) {
    const svg = await readFile(file, 'utf8');
    if (!svg.includes('viewBox="0 0 24 24"'))
      fail('icons.viewbox', `${rel(file)} must declare viewBox="0 0 24 24".`);
    if (/<(?:linear|radial)Gradient\b/iu.test(svg))
      fail('icons.no-gradient', `${rel(file)} template glyph must not contain gradients.`);
    for (const match of svg.matchAll(/\b(?:fill|stroke)="([^"]+)"/gu)) {
      const value = match[1].toLowerCase();
      if (!['none', '#000', '#000000', 'black', 'currentcolor'].includes(value))
        fail(
          'icons.monochrome',
          `${rel(file)} template glyph has non-template color "${match[1]}".`,
        );
    }
  }
  const appIcon = await readFile(path.join(root, 'native/brand/app-icon.svg'), 'utf8');
  if (!appIcon.includes('viewBox="0 0 1024 1024"'))
    fail('icons.app-viewbox', 'native/brand/app-icon.svg must declare viewBox="0 0 1024 1024".');

  // 6. Synthetic fixtures only: scan tests/ for credential/token/cookie/HAR/home-path leaks.
  const testFiles = await listFiles(path.join(root, 'tests'));
  const secretPatterns = [
    { re: /Authorization:\s*Bearer\s+[A-Za-z0-9._-]{20,}/u, msg: 'Bearer token' },
    { re: /__Secure-next-auth\.session-token/u, msg: 'ChatGPT session cookie' },
    { re: /\bsk-[A-Za-z0-9]{20,}/u, msg: 'API key' },
    { re: /"log"\s*:\s*\{\s*"version"\s*:\s*"1\.2"/u, msg: 'HAR archive' },
    {
      re: /\/Users\/(?!(?:a|me|user|test|example|alice|bob)\/)[A-Za-z0-9._-]{3,}\//u,
      msg: 'machine-specific /Users/ path',
    },
  ];
  for (const file of testFiles) {
    if (path.basename(file) === 'invariants.test.js') continue;
    const raw = await readFile(file, 'utf8');
    for (const pat of secretPatterns) {
      if (pat.re.test(raw))
        fail('tests.synthetic-only', `${rel(file)} appears to contain a ${pat.msg}.`);
    }
  }

  // 7. No dangling local doc references in active rules, code, scripts, or tests.
  const docRefTargets = [
    path.join(root, 'AGENTS.md'),
    path.join(root, 'CONTRIBUTING.md'),
    path.join(root, 'THIRD_PARTY_NOTICES.md'),
    ...srcFiles,
    ...swiftFiles,
    ...testFiles,
    ...(await listFiles(path.join(root, 'scripts'))),
  ];
  for (const file of docRefTargets) {
    if (!existsSync(file)) continue;
    const raw = await readFile(file, 'utf8');
    for (const match of raw.matchAll(/\bdocs\/[A-Za-z0-9._/-]+\.md\b/gu)) {
      const target = path.join(root, match[0]);
      if (!existsSync(target))
        fail('docs.no-dangling-links', `${rel(file)} references missing doc "${match[0]}".`);
    }
  }

  return errors;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const errors = await checkInvariants();
  if (errors.length) {
    for (const error of errors) process.stderr.write(`FAIL ${error}\n`);
    process.exit(1);
  }
  process.stdout.write(
    'PASS: all repository boundary, security, metadata, and icon invariants hold.\n',
  );
}
