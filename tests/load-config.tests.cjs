const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const workflow = fs.readFileSync(path.join(__dirname, '..', '.github', 'workflows', 'load-config.yml'), 'utf8');
const match = workflow.match(/^          script: \|\r?\n((?: {12}[^\r\n]*(?:\r?\n|$)|[ \t]*\r?\n)*)/m);
assert.ok(match, 'Missing loader script');
const load = new Function('require', 'process', 'core', match[1].replace(/^ {12}/gm, ''));

function run(config, channel = 'build', configPath = '.github/workflow-config.json') {
  const outputs = {};
  const readFileSync = (file, encoding) => {
    assert.equal(file, configPath);
    assert.equal(encoding, 'utf8');
    return JSON.stringify(config);
  };
  const mockRequire = name => name === 'fs' ? { readFileSync } : require(name);
  load(mockRequire, { env: { CONFIG_CHANNEL: channel, CONFIG_PATH: configPath } }, { setOutput(name, value) { outputs[name] = value; } });
  return outputs;
}

const fixture = {
  solution: 'Product.sln',
  dotnetVersion: '9.0.x',
  packagePath: 'src/*.nupkg',
  projects: [{ name: 'app', project: 'App.csproj' }],
  installers: [{ name: 'setup', project: 'Setup.wixproj', properties: { Platform: 'x64' }, 'signed-files': ['app/portable/app.exe'] }],
  snapshotInstallerProperties: { Version: '{version}', OutputName: 'setup-{version}' },
  signingPatterns: ['app.exe', 'App.*.dll'],
};

test('loads the same projects and signed-file verification for every channel', () => {
  for (const channel of ['build', 'snapshot', 'release']) {
    const outputs = run(fixture, channel);
    assert.equal(outputs.solution, 'Product.sln');
    assert.equal(outputs['dotnet-version'], '9.0.x');
    assert.equal(outputs['package-path'], 'src/*.nupkg');
    assert.deepEqual(JSON.parse(outputs.projects), fixture.projects);
    const installer = JSON.parse(outputs.installers)[0];
    assert.deepEqual(installer['signed-files'], ['app/portable/app.exe']);
    assert.deepEqual(installer.properties, channel === 'snapshot' ? { Platform: 'x64', Version: '{version}', OutputName: 'setup-{version}' } : { Platform: 'x64' });
    assert.equal(outputs['signing-patterns'], 'app.exe\nApp.*.dll');
  }
});

test('package path arrays become newline-separated globs while strings remain supported', () => {
  const config = { ...fixture, packagePath: ['Library/bin/Release/*.nupkg', 'Plugin/bin/Release/*.nupkg'] };
  assert.equal(run(config)['package-path'], 'Library/bin/Release/*.nupkg\nPlugin/bin/Release/*.nupkg');
  assert.equal(run({ ...fixture, packagePath: [] })['package-path'], '');
});

test('dotnet version arrays become newline-separated versions while strings remain supported', () => {
  const config = { ...fixture, dotnetVersion: ['8.0.x', '10.0.x'] };
  assert.equal(run(config)['dotnet-version'], '8.0.x\n10.0.x');
  assert.equal(run(fixture)['dotnet-version'], '9.0.x');
});

test('automatic verification survives configuration loading and receives the signing patterns', () => {
  const config = { ...fixture, installers: [{ ...fixture.installers[0], 'signed-files': 'all' }] };
  for (const channel of ['build', 'snapshot', 'release']) {
    assert.equal(JSON.parse(run(config, channel).installers)[0]['signed-files'], 'all');
  }
  const codesign = fs.readFileSync(path.join(__dirname, '..', '.github', 'workflows', 'codesign.yml'), 'utf8');
  const rebuild = codesign.split('      - name: Rebuild installers from signed binaries')[1].split('      - name: Upload unsigned rebuilt installers')[0];
  assert.ok(rebuild.includes('signed-patterns: ${{ inputs.signing-patterns }}'));
  assert.ok(rebuild.includes("signed-binaries: ${{ needs.sign-binaries.result == 'success' && 'signed-binaries' || '' }}"));
});

test('allows library-only and installer-only configurations with shared workflow defaults', () => {
  assert.deepEqual(run({ solution: 'Library.sln' }), {
    solution: 'Library.sln', 'dotnet-version': '10.0.x', 'package-path': '',
    projects: '[]', installers: '[]', 'signing-patterns': '*.exe',
  });
  const installer = { name: 'setup', project: 'Setup.wixproj' };
  assert.deepEqual(JSON.parse(run({ solution: 'Product.sln', installers: [installer] }, 'release').installers), [installer]);
});

test('invalid configuration fails rather than producing partial outputs', () => {
  for (const [config, channel, configPath, error] of [
    [fixture, 'weekly', '.github/config.json', /Unknown workflow channel/],
    [fixture, 'build', '../config.json', /relative to the repository/],
    [{}, 'build', 'config.json', /solution is required/],
    [{ ...fixture, dotnetVersion: [] }, 'build', 'config.json', /dotnetVersion/],
    [{ ...fixture, dotnetVersion: ['8.0.x', ''] }, 'build', 'config.json', /dotnetVersion/],
    [{ ...fixture, dotnetVersion: '8.0.x\n10.0.x' }, 'build', 'config.json', /dotnetVersion/],
    [{ solution: 'a', projects: {} }, 'build', 'config.json', /projects must be an array/],
    [{ ...fixture, packagePath: ['valid.nupkg', ''] }, 'build', 'config.json', /packagePath array entries/],
    [{ ...fixture, packagePath: ['bad\npattern'] }, 'build', 'config.json', /packagePath array entries/],
    [{ ...fixture, signingPatterns: [] }, 'build', 'config.json', /Signing patterns/],
    [{ ...fixture, signingPatterns: ['bad\npattern'] }, 'build', 'config.json', /Signing patterns/],
    [{ ...fixture, snapshotInstallerProperties: null }, 'snapshot', 'config.json', /snapshotInstallerProperties/],
    [{ ...fixture, installers: [{ 'signed-files': [] }] }, 'release', 'config.json', /signed-files/],
    [{ ...fixture, installers: [{ 'signed-files': 'invalid' }] }, 'release', 'config.json', /signed-files/],
    [{ ...fixture, installers: [{ properties: null }] }, 'release', 'config.json', /Installer properties/],
  ]) assert.throws(() => run(config, channel, configPath), error);
});

test('loads caller checkout using read-only permissions and exposes outputs', () => {
  assert.match(workflow, /contents: read/);
  assert.match(workflow, /uses: actions\/checkout@v7\.0\.1/);
  assert.match(workflow, /persist-credentials: false/);
  for (const name of ['solution', 'dotnet-version', 'package-path', 'projects', 'installers', 'signing-patterns']) {
    assert.ok(workflow.includes(`value: \${{ jobs.load.outputs.${name} }}`));
  }
});
