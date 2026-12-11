import assert from 'node:assert/strict';
import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const webRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const sourceRoot = path.join(webRoot, 'src');
const adminClientPath = path.join(sourceRoot, 'lib', 'supabase', 'admin.ts');
const sourceExtensions = ['.ts', '.tsx', '.js', '.jsx', '.mjs'];

async function sourceFiles(directory) {
  const entries = await readdir(directory, { withFileTypes: true });
  const nested = await Promise.all(entries.map(async (entry) => {
    const entryPath = path.join(directory, entry.name);
    if (entry.isDirectory()) return sourceFiles(entryPath);
    return sourceExtensions.some((extension) => entry.name.endsWith(extension))
      ? [entryPath]
      : [];
  }));
  return nested.flat();
}

function importSpecifiers(source) {
  const specifiers = new Set();
  for (const match of source.matchAll(/\b(?:from\s*|import\s*\()\s*['"]([^'"]+)['"]/g)) {
    specifiers.add(match[1]);
  }
  for (const match of source.matchAll(/^\s*import\s*['"]([^'"]+)['"]/gm)) {
    specifiers.add(match[1]);
  }
  return [...specifiers];
}

async function resolveSourceImport(importer, specifier) {
  let basePath;
  if (specifier.startsWith('@/')) {
    basePath = path.join(sourceRoot, specifier.slice(2));
  } else if (specifier.startsWith('.')) {
    basePath = path.resolve(path.dirname(importer), specifier);
  } else {
    return null;
  }

  const candidates = path.extname(basePath)
    ? [basePath]
    : [...sourceExtensions.map((extension) => `${basePath}${extension}`), ...sourceExtensions.map((extension) => path.join(basePath, `index${extension}`))];
  for (const candidate of candidates) {
    try {
      await readFile(candidate);
      return candidate;
    } catch {
      // Try the next supported source extension.
    }
  }
  return null;
}

test('client component import graphs cannot reach the privileged Supabase client', async () => {
  const files = await sourceFiles(sourceRoot);
  const clientEntries = [];
  for (const file of files) {
    const source = await readFile(file, 'utf8');
    if (/^\s*['"]use client['"]\s*;?/m.test(source)) clientEntries.push(file);
  }

  assert.ok(clientEntries.length > 0, 'Expected to find client component entry points');
  const visited = new Set();
  const pending = [...clientEntries];
  while (pending.length > 0) {
    const current = pending.pop();
    if (!current || visited.has(current)) continue;
    visited.add(current);
    assert.notEqual(
      path.resolve(current),
      path.resolve(adminClientPath),
      `Client import graph reaches ${path.relative(webRoot, adminClientPath)}`,
    );

    const source = await readFile(current, 'utf8');
    for (const specifier of importSpecifiers(source)) {
      const imported = await resolveSourceImport(current, specifier);
      if (imported) pending.push(imported);
    }
  }
});

test('privileged Supabase client is guarded by the server-only marker', async () => {
  const adminSource = await readFile(adminClientPath, 'utf8');
  assert.match(adminSource, /^import\s+['"]server-only['"]/);
  assert.match(adminSource, /SUPABASE_SECRET_KEY/);
  assert.match(adminSource, /SUPABASE_SERVICE_ROLE_KEY/);
});