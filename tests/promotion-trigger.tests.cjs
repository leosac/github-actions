const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const net = require('node:net');
const { spawn, spawnSync } = require('node:child_process');
const { test } = require('node:test');

const workflowsDirectory = path.join(__dirname, '..', '.github', 'workflows');
const workflow = fs.readFileSync(path.join(workflowsDirectory, 'promote-release.yml'), 'utf8');
const publish = fs.readFileSync(path.join(__dirname, '..', 'actions', 'publish-release', 'action.yml'), 'utf8');
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;

function scriptFor(name, source = workflow, globals = []) {
  const section = source.split(/^      - name: /m).find(value => value.startsWith(`${name}\r\n`) || value.startsWith(`${name}\n`));
  assert.ok(section, `Missing step: ${name}`);
  const script = section.match(/^          script: \|\r?\n((?: {12}[^\r\n]*(?:\r?\n|$)|[ \t]*\r?\n)*)/m);
  assert.ok(script, `Missing script: ${name}`);
  return new AsyncFunction('github', 'context', 'core', 'require', 'process', ...globals, script[1].replace(/^ {12}/gm, ''));
}

const verifySource = scriptFor('Verify source build and tag');
const verifyProvenance = scriptFor('Verify tag build provenance');

function fixture(eventName = 'workflow_run') {
  const outputs = {};
  const notices = [];
  const calls = [];
  const env = {
    BUILD_RUN_ID: '123', RELEASE_TAG: '', BUILD_SHA: 'commit', BUILD_ATTEMPT: '2',
    BUILD_WORKFLOW: '.github/workflows/build.yml', PROMOTION_ENVIRONMENT: 'publish', PREPARE_ONLY: 'true', REQUIRE_APPROVAL: 'true'
  };
  const warnings = [];
  const context = {
    eventName, ref: 'refs/heads/main', repo: { owner: 'leosac', repo: 'library' },
    payload: { workflow_run: { id: 123, run_attempt: 2 } }
  };
  const run = {
    event: 'push', status: 'completed', conclusion: 'success', path: env.BUILD_WORKFLOW,
    repository: { full_name: 'leosac/library' }, head_repository: { full_name: 'leosac/library' },
    head_sha: 'commit', run_attempt: 2
  };
  const provenance = {
    repository: 'leosac/library', run_id: '123', run_attempt: '2', sha: 'commit',
    ref: 'refs/tags/v1.0', event: 'push', workflow_ref: 'leosac/library/.github/workflows/build.yml@refs/tags/v1.0'
  };
  const environment = { protection_rules: [{ type: 'required_reviewers', reviewers: [{ type: 'User', reviewer: { login: 'release-owner' } }] }] };
  const summary = {
    addHeading() { return this; }, addLink() { return this; }, addRaw() { return this; },
    async write() { calls.push('summary'); }
  };
  const core = { setOutput(name, value) { outputs[name] = value; }, notice(value) { notices.push(value); }, warning(value) { warnings.push(value); }, summary };
  const github = { rest: {
    repos: {
      async get() { return { data: { default_branch: 'main' } }; },
      async getEnvironment(args) { calls.push('environment'); assert.equal(args.environment_name, 'publish'); return { data: environment }; }
    },
    actions: { async getWorkflowRun(args) { assert.equal(args.run_id, 123); return { data: run }; } },
    git: {
      async getRef(args) { calls.push('tag'); assert.equal(args.ref, 'tags/v1.0'); return { data: { object: { type: 'commit', sha: 'commit' } } }; },
      async getTag() { calls.push('annotated-tag'); return { data: { object: { type: 'commit', sha: 'commit' } } }; }
    }
  } };
  const mockRequire = name => {
    assert.equal(name, 'fs');
    return { readFileSync(file) { assert.equal(file, 'provenance/build.json'); return JSON.stringify(provenance); } };
  };
  return {
    outputs, notices, warnings, calls, env, context, run, provenance, environment, github,
    source: () => verifySource(github, context, core, mockRequire, { env }),
    verify: () => verifyProvenance(github, context, core, mockRequire, { env })
  };
}

test('all external action references use the verified latest stable releases', () => {
  const releases = {
    'actions/checkout': 'v7.0.1', 'actions/setup-dotnet': 'v6.1.0',
    'actions/upload-artifact': 'v7.0.2', 'actions/download-artifact': 'v8.0.2',
    'actions/github-script': 'v9.0.0', 'NuGet/login': 'v1.2.0',
    'docker/login-action': 'v4.8.0', 'docker/build-push-action': 'v7.4.0'
  };
  for (const file of fs.readdirSync(workflowsDirectory).filter(file => file.endsWith('.yml'))) {
    const text = fs.readFileSync(path.join(workflowsDirectory, file), 'utf8');
    for (const [, action, version] of text.matchAll(/uses: ([\w/-]+)@([^\s]+)/g)) {
      if (action.startsWith('leosac/')) continue;
      assert.equal(version, releases[action], `${file}: ${action}`);
    }
  }
});

test('workflow completion uses the exact build and exports the provenance tag', async () => {
  const f = fixture();
  await f.source();
  await f.verify();
  assert.deepEqual(f.outputs, { sha: 'commit', attempt: '2', tag: 'v1.0' });
  assert.deepEqual(f.calls, ['tag', 'environment', 'summary']);
});

test('manual dispatch remains supported without changing its approval requirements', async () => {
  const f = fixture('workflow_dispatch');
  f.env.RELEASE_TAG = 'v1.0';
  await f.source();
  await f.verify();
  assert.equal(f.outputs.tag, 'v1.0');
  assert.ok(!f.calls.includes('environment'));
});

test('opt-out of approval promotes workflow_run builds without reviewers and warns', async () => {
  const f = fixture();
  f.env.REQUIRE_APPROVAL = 'false';
  f.environment.protection_rules = [];
  await f.source();
  await f.verify();
  assert.equal(f.outputs.tag, 'v1.0');
  assert.deepEqual(f.calls, ['tag', 'summary']);
  assert.equal(f.warnings.length, 1);
  assert.match(f.warnings[0], /Unattended promotion/);
});

test('opt-out of approval leaves manual dispatch unchanged', async () => {
  const f = fixture('workflow_dispatch');
  f.env.REQUIRE_APPROVAL = 'false';
  await f.source();
  await f.verify();
  assert.equal(f.outputs.tag, 'v1.0');
  assert.ok(!f.calls.includes('environment'));
  assert.deepEqual(f.warnings, []);
});

test('approval requirement is wired from the workflow input and defaults to required', () => {
  assert.match(workflow, /REQUIRE_APPROVAL: \$\{\{ inputs\.require-approval \}\}/);
  assert.match(workflow, /require-approval:\r?\n\s+description:[^\r\n]*\r?\n\s+type: boolean\r?\n\s+default: true/);
});

for (const [name, change, error] of [
  ['unmigrated caller', f => { f.env.PREPARE_ONLY = 'false'; }, /caller-owned publish job/],
  ['unsupported event', f => { f.context.eventName = 'push'; }, /requires workflow_dispatch or workflow_run/],
  ['invalid ID', f => { f.env.BUILD_RUN_ID = 'bad'; }, /Invalid build run ID/],
  ['unsafe numeric ID', f => { f.env.BUILD_RUN_ID = '9007199254740993'; }, /safe integer/],
  ['different triggering run', f => { f.context.payload.workflow_run.id = 456; }, /match the triggering/],
  ['wrong promotion branch', f => { f.context.ref = 'refs/heads/feature'; }, /default branch/],
  ['failed build', f => { f.run.conclusion = 'failure'; }, /successful push build/],
  ['unfinished build', f => { f.run.status = 'in_progress'; }, /successful push build/],
  ['pull request build', f => { f.run.event = 'pull_request'; }, /successful push build/],
  ['wrong workflow', f => { f.run.path = '.github/workflows/other.yml'; }, /successful push build/],
  ['foreign repository', f => { f.run.repository.full_name = 'other/library'; }, /successful push build/],
  ['fork head', f => { f.run.head_repository.full_name = 'fork/library'; }, /successful push build/],
  ['changed attempt', f => { f.run.run_attempt = 3; }, /rerun after/]
]) {
  test(`rejects ${name}`, async () => {
    const f = fixture();
    change(f);
    await assert.rejects(f.source(), error);
    assert.deepEqual(f.outputs, {});
  });
}

test('successful branch builds skip promotion without checking out source or requesting approval', async () => {
  const f = fixture();
  f.provenance.ref = 'refs/heads/main';
  f.provenance.workflow_ref = 'leosac/library/.github/workflows/build.yml@refs/heads/main';
  await f.verify();
  assert.equal(f.outputs.tag, undefined);
  assert.equal(f.notices.length, 1);
  assert.deepEqual(f.calls, []);
});

for (const [name, change, error] of [
  ['mismatched provenance', f => { f.provenance.sha = 'different'; }, /provenance does not match/],
  ['mismatched attempt', f => { f.provenance.run_attempt = '1'; }, /provenance does not match/],
  ['mismatched explicit tag', f => { f.env.RELEASE_TAG = 'v2.0'; }, /requested tag/],
  ['empty tag', f => { f.provenance.ref = 'refs/tags/'; f.provenance.workflow_ref = 'leosac/library/.github/workflows/build.yml@refs/tags/'; }, /tag push build/],
  ['unprotected environment', f => { f.environment.protection_rules = []; }, /Configure required reviewers/],
  ['wait timer only', f => { f.environment.protection_rules = [{ type: 'wait_timer', wait_timer: 10 }]; }, /Configure required reviewers/],
  ['empty reviewer list', f => { f.environment.protection_rules[0].reviewers = []; }, /Configure required reviewers/],
  ['moved tag', f => { f.github.rest.git.getRef = async () => ({ data: { object: { type: 'commit', sha: 'different' } } }); }, /tag does not point/]
]) {
  test(`rejects ${name} before publishing is eligible`, async () => {
    const f = fixture();
    change(f);
    await assert.rejects(f.verify(), error);
    assert.equal(f.outputs.tag, undefined);
  });
}

test('environment API errors fail explicitly instead of bypassing approval', async () => {
  const f = fixture();
  f.github.rest.repos.getEnvironment = async () => { throw new Error('Forbidden'); };
  await assert.rejects(f.verify(), /Forbidden/);
  assert.equal(f.outputs.tag, undefined);
});

test('annotated tags resolve to the verified commit', async () => {
  const f = fixture();
  f.github.rest.git.getRef = async () => ({ data: { object: { type: 'tag', sha: 'annotation' } } });
  await f.verify();
  assert.equal(f.outputs.tag, 'v1.0');
  assert.ok(f.calls.includes('annotated-tag'));
});

test('preparation exports verified identity and publishing action retains integrity guards', () => {
  assert.match(workflow, /tag: \$\{\{ steps\.provenance\.outputs\.tag \}\}/);
  assert.match(workflow, /value: \$\{\{ jobs\.verify\.outputs\.tag \}\}/);
  assert.match(workflow, /needs\.verify\.outputs\.tag != ''/);
  assert.doesNotMatch(workflow, /^  publish:/m);
  assert.match(publish, /RELEASE_TAG: \$\{\{ inputs\.tag \}\}/);
  assert.match(publish, /Source build changed during promotion/);
  assert.match(publish, /Tag moved during promotion/);
  assert.match(publish, /Package hash mismatch/);
});

test('promotion signs before publishing unless a verified signing run is provided', () => {
  assert.match(workflow, /if: inputs\.sign && inputs\.signing-run-id == '' && needs\.verify\.outputs\.tag != ''/);
  assert.match(workflow, /needs: \[verify, sign\]/);
  assert.match(workflow, /run\.head_sha !== process\.env\.BUILD_SHA/);
  assert.match(workflow, /if: \$\{\{ !inputs\.sign && inputs\.signing-run-id == '' \}\}/);
  assert.match(workflow, /pattern: deliverables-signed-attempt-/);
});

test('docker images are pushed only from the verified commit, latest only from the default branch, and weekly uses the weekly tag', () => {
  assert.match(publish, /ref: \$\{\{ inputs\.build-sha \}\}\r?\n\s+path: docker-source/);
  assert.match(publish, /\['behind', 'identical'\]\.includes\(comparison\.status\) && process\.env\.PRERELEASE !== 'true'/);
  const weekly = fs.readFileSync(path.join(workflowsDirectory, 'prerelease.yml'), 'utf8');
  assert.match(weekly, /\$\{base\}-weekly/);
  assert.match(weekly, /environment: \$\{\{ inputs\.environment \|\| \(inputs\.channel == 'snapshot' && 'publish' \|\| 'weekly'\) \}\}/);
  assert.doesNotMatch(weekly, /latest\b.*docker|:latest/);
});

const attachmentSection = publish.split(/^    - name: /m).find(value => value.startsWith('Attach packages and publish release'));
assert.ok(attachmentSection, 'Missing release attachment step');
const attachmentMatch = attachmentSection.match(/^        script: \|\r?\n((?: {10}[^\r\n]*(?:\r?\n|$)|[ \t]*\r?\n)*)/m);
assert.ok(attachmentMatch, 'Missing release attachment script');
const attachRelease = new AsyncFunction('github', 'context', 'core', 'require', 'process', attachmentMatch[1].replace(/^ {10}/gm, ''));

function attachmentFixture({ emptyPackage = false, failUpload = false, deliverables = false, packages = true } = {}) {
  const calls = [];
  const notices = [];
  const files = {
    'promotion-packages/package.nupkg': emptyPackage ? '' : 'package bytes',
    'promotion-packages/package.snupkg': 'symbols',
    'promotion-packages/notes.txt': 'not a package',
    'promotion-reports/nested/dependency-audit.stderr.log': '',
    'promotion-reports/packages.json': 'manifest',
    'promotion-deliverables/binaries/app-1.0-win-x64.zip': 'zip bytes',
    'promotion-deliverables/installers/app-1.0.msi': 'msi bytes',
    'promotion-deliverables/SHA256SUMS-windows-latest.txt': 'sums',
    'promotion-deliverables/deliverables-windows-latest.json': '[]'
  };
  const directories = {
    'promotion-packages': [['package.nupkg', false], ['package.snupkg', false], ['notes.txt', false]],
    'promotion-reports': [['nested', true], ['packages.json', false]],
    'promotion-reports/nested': [['dependency-audit.stderr.log', false]],
    'promotion-deliverables': [['binaries', true], ['installers', true], ['SHA256SUMS-windows-latest.txt', false], ['deliverables-windows-latest.json', false]],
    'promotion-deliverables/binaries': [['app-1.0-win-x64.zip', false]],
    'promotion-deliverables/installers': [['app-1.0.msi', false]]
  };
  const available = directory => directories[directory] && (packages || directory.startsWith('promotion-deliverables') || directory === 'promotion-reports') && (deliverables || !directory.startsWith('promotion-deliverables'));
  const mockFs = {
    existsSync(directory) { return Boolean(available(directory.replaceAll('\\', '/'))); },
    readdirSync(directory) {
      return directories[directory.replaceAll('\\', '/')].map(([name, isDirectory]) => ({ name, isDirectory: () => isDirectory }));
    },
    readFileSync(file) { return Buffer.from(files[file.replaceAll('\\', '/')]); }
  };
  const github = { rest: { repos: {
    async uploadReleaseAsset(args) {
      calls.push(['upload', args.name, args.data.toString()]);
      if (failUpload) throw new Error('upload failed');
    },
    async updateRelease(args) { calls.push(['publish', args.draft]); return { data: { html_url: 'release-url' } }; }
  } } };
  const core = {
    notice(message) { notices.push(message); },
    summary: { addHeading() { return this; }, addLink() { return this; }, async write() { calls.push(['summary']); } }
  };
  const mockRequire = name => name === 'fs' ? mockFs : require(name);
  return { calls, notices, run: () => attachRelease(github, { repo: { owner: 'owner', repo: 'repo' } }, core, mockRequire, { env: { RELEASE_ID: '123' } }) };
}

test('publishes the release attaching only package assets', async () => {
  const f = attachmentFixture();
  await f.run();
  assert.deepEqual(f.calls, [
    ['upload', 'package.nupkg', 'package bytes'],
    ['upload', 'package.snupkg', 'symbols'],
    ['publish', false],
    ['summary']
  ]);
  assert.equal(f.notices.length, 0);
});

test('attaches marked deliverables and checksums but never manifests or reports', async () => {
  const f = attachmentFixture({ deliverables: true });
  await f.run();
  assert.deepEqual(f.calls.map(call => call[0] === 'upload' ? call[1] : call[0]), [
    'package.nupkg', 'package.snupkg', 'app-1.0-win-x64.zip', 'app-1.0.msi', 'SHA256SUMS-windows-latest.txt', 'publish', 'summary'
  ]);
});

test('releases without NuGet packages attach only deliverables', async () => {
  const f = attachmentFixture({ deliverables: true, packages: false });
  await f.run();
  assert.deepEqual(f.calls.map(call => call[0] === 'upload' ? call[1] : call[0]), [
    'app-1.0-win-x64.zip', 'app-1.0.msi', 'SHA256SUMS-windows-latest.txt', 'publish', 'summary'
  ]);
});

test('rejects empty package assets instead of publishing the release', async () => {
  const f = attachmentFixture({ emptyPackage: true });
  await assert.rejects(f.run(), /Cannot attach empty release asset/);
  assert.deepEqual(f.calls, []);
});

test('release attachment failures prevent release publication', async () => {
  const f = attachmentFixture({ failUpload: true });
  await assert.rejects(f.run(), /upload failed/);
  assert.deepEqual(f.calls, [['upload', 'package.nupkg', 'package bytes']]);
});

const prerelease = fs.readFileSync(path.join(workflowsDirectory, 'prerelease.yml'), 'utf8');
const determineChannelVersion = scriptFor('Determine channel version', prerelease, ['Date']);

function channelFixture({ channel = 'snapshot', tag = 'v1.2.3', status, runNumber = '57', projectVersion = '', versionOverride = '', appendRunNumber = 'true' } = {}) {
  const outputs = {};
  const notices = [];
  const calls = [];
  const repo = { owner: 'leosac', repo: 'worker' };
  const github = { rest: { repos: { async getLatestRelease(args) {
    calls.push('release');
    assert.deepEqual(args, repo);
    if (status) throw Object.assign(new Error(`Release lookup failed: ${status}`), { status });
    return { data: { tag_name: tag } };
  } } } };
  const core = { setOutput(name, value) { outputs[name] = value; }, notice(message) { notices.push(message); } };
  class FixedDate extends Date {
    constructor() { super('2026-12-03T23:59:59Z'); }
  }
  return {
    outputs, notices, calls,
    run: () => determineChannelVersion(github, { repo }, core, require, { env: { CHANNEL: channel, RUN_NUMBER: runNumber, PROJECT_VERSION: projectVersion, VERSION_OVERRIDE: versionOverride, APPEND_RUN_NUMBER: appendRunNumber } }, FixedDate)
  };
}

test('daily snapshots omit only the run number and preserve override and automatic patch semantics', async () => {
  for (const [options, expected] of [
    [{ versionOverride: '1.28.0' }, '1.28.0-snapshot.20261203'],
    [{ projectVersion: '1.27.0' }, '1.27.0-snapshot.20261203'],
    [{ status: 404 }, '0.0.1-snapshot.20261203']
  ]) {
    for (const runNumber of ['57', '58', '']) {
      const f = channelFixture({ ...options, appendRunNumber: 'false', runNumber });
      await f.run();
      assert.deepEqual(f.outputs, { value: expected });
    }
  }
});

test('run-number option leaves weekly versions unchanged', async () => {
  const f = channelFixture({ channel: 'weekly', versionOverride: '1.28.0', appendRunNumber: 'false' });
  await f.run();
  assert.deepEqual(f.outputs, { value: '1.28.0-weekly' });
});

test('run-number option is wired to the version generation step', () => {
  assert.match(prerelease, /APPEND_RUN_NUMBER: \$\{\{ inputs\.append-run-number \}\}/);
  assert.match(prerelease, /append-run-number:\r?\n\s+description:[^\r\n]*\r?\n\s+type: boolean\r?\n\s+default: true/);
});

for (const [channel, expected] of [['snapshot', '0.0.1-snapshot.20261203.57'], ['weekly', '0.0.0-weekly']]) {
  test(`${channel} succeeds without a published release and reports the fallback`, async () => {
    const f = channelFixture({ channel, status: 404 });
    await f.run();
    assert.deepEqual(f.outputs, { value: expected });
    assert.deepEqual(f.notices, ['No published release found; using 0.0.0 as the channel base version.']);
  });
}

for (const status of [401, 403, 500]) {
  test(`channel preparation fails explicitly on release API status ${status}`, async () => {
    const f = channelFixture({ status });
    await assert.rejects(f.run(), error => error.status === status);
    assert.deepEqual(f.outputs, {});
    assert.deepEqual(f.notices, []);
  });
}

test('snapshot increments the release patch and stamps the UTC date and run number', async () => {
  const f = channelFixture();
  await f.run();
  assert.deepEqual(f.outputs, { value: '1.2.4-snapshot.20261203.57' });
  assert.deepEqual(f.notices, []);
});

test('weekly preserves the release base version without snapshot stamping', async () => {
  const f = channelFixture({ channel: 'weekly', tag: '1.2.3+metadata' });
  await f.run();
  assert.deepEqual(f.outputs, { value: '1.2.3-weekly' });
});

for (const tag of ['', 'release', null, 'v1.2']) {
  test(`channel preparation rejects malformed release tag ${JSON.stringify(tag)}`, async () => {
    const f = channelFixture({ tag });
    await assert.rejects(f.run(), /Invalid channel base version|no valid tag name/);
    assert.deepEqual(f.outputs, {});
  });
}

for (const [channel, expected] of [['snapshot', '1.27.0-snapshot.20261203.57'], ['weekly', '1.27.0-weekly']]) {
  test(`${channel} prefers the project version without querying releases`, async () => {
    const f = channelFixture({ channel, projectVersion: '1.27.0', status: 403 });
    await f.run();
    assert.deepEqual(f.outputs, { value: expected });
    assert.deepEqual(f.calls, []);
    assert.deepEqual(f.notices, ["Using repository project version '1.27.0' as the channel base version."]);
  });
}

test('channel preparation rejects unknown channels and invalid snapshot run numbers', async () => {
  for (const options of [{ channel: 'other' }, { runNumber: '0' }, { runNumber: 'bad' }]) {
    const f = channelFixture(options);
    await assert.rejects(f.run(), /Unknown channel|Invalid snapshot run number/);
    assert.deepEqual(f.outputs, {});
  }
});

for (const [channel, expected] of [['snapshot', '1.28.0-snapshot.20261203.57'], ['weekly', '1.28.0-weekly']]) {
  test(`${channel} overrides only the numeric prefix and retains the automatic suffix`, async () => {
    const f = channelFixture({ channel, versionOverride: '1.28.0', projectVersion: 'invalid', status: 403 });
    await f.run();
    assert.deepEqual(f.outputs, { value: expected });
    assert.deepEqual(f.calls, []);
    assert.deepEqual(f.notices, ["Using explicit version prefix '1.28.0'."]);
  });
}

test('snapshot prefix overrides accept a final version of exactly 128 characters', async () => {
  const versionOverride = `${'1'.repeat(103)}.0.0`;
  const expected = `${versionOverride}-snapshot.20261203.57`;
  assert.equal(expected.length, 128);
  const f = channelFixture({ versionOverride });
  await f.run();
  assert.deepEqual(f.outputs, { value: expected });
  assert.deepEqual(f.calls, []);
});

test('snapshot prefix overrides reject a final version longer than 128 characters', async () => {
  const f = channelFixture({ versionOverride: `${'1'.repeat(104)}.0.0` });
  await assert.rejects(f.run(), /128-character Docker tag limit/);
  assert.deepEqual(f.outputs, {});
  assert.deepEqual(f.calls, []);
});

test('snapshot prefix overrides still require a valid run number', async () => {
  const f = channelFixture({ versionOverride: '1.28.0', runNumber: 'invalid' });
  await assert.rejects(f.run(), /Invalid snapshot run number/);
  assert.deepEqual(f.outputs, {});
  assert.deepEqual(f.calls, []);
});

for (const versionOverride of ['1.28', '1.28.0-snapshot.manual.1', '1.28.0-weekly', 'v1.28.0', '01.28.0', '1.28.0+build', '1.28.0\n', ' 1.28.0']) {
  test(`rejects invalid snapshot prefix override ${JSON.stringify(versionOverride)}`, async () => {
    const f = channelFixture({ versionOverride });
    await assert.rejects(f.run(), /Invalid snapshot version override/);
    assert.deepEqual(f.outputs, {});
    assert.deepEqual(f.calls, []);
  });
}

const projectSection = prerelease.split(/^      - name: /m).find(value => value.startsWith('Read project version'));
assert.ok(projectSection, 'Missing project version reader');
test('preparation wires project metadata and override inputs and skips metadata for overrides', () => {
  assert.match(prerelease, /PROJECT_VERSION: \$\{\{ steps\.project-version\.outputs\.value \}\}/);
  assert.match(prerelease, /VERSION_OVERRIDE: \$\{\{ inputs\.version \}\}/);
  assert.match(prerelease, /uses: actions\/checkout@v7\.0\.1\r?\n\s+if: inputs\.version == ''/);
  assert.match(projectSection, /if: inputs\.version == ''/);
});
const projectScript = projectSection.match(/^        run: \|\r?\n((?: {10}[^\r\n]*(?:\r?\n|$)|[ \t]*\r?\n)*)/m);
assert.ok(projectScript, 'Missing project version script');
const readProjectVersion = projectScript[1].replace(/^ {10}/gm, '');

const projectFixtures = [
  { name: '.NET version takes precedence over package.json', props: '<Project><PropertyGroup><ProductReleaseVersion>1.27.0</ProductReleaseVersion></PropertyGroup></Project>', package: '{"version":"9.0.0"}', expected: '1.27.0' },
  { name: 'namespaced .NET version is read and trimmed', props: '<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003"><PropertyGroup><ProductReleaseVersion> 2.3.4 </ProductReleaseVersion></PropertyGroup></Project>', expected: '2.3.4' },
  { name: 'JavaScript version is read from package.json', package: '{"version":"3.4.5-beta.1+build"}', expected: '3.4.5-beta.1+build' },
  { name: 'missing .NET property falls back to package.json', props: '<Project><PropertyGroup><Other>1</Other></PropertyGroup></Project>', package: '{"version":"4.5.6"}', expected: '4.5.6' },
  { name: 'missing project versions allow release fallback', expected: '' },
  { name: 'invalid XML fails instead of using package.json', props: '<Project>', package: '{"version":"1.2.3"}', error: /XML|Unexpected end|unclosed/i },
  { name: 'empty .NET version fails explicitly', props: '<Project><PropertyGroup><ProductReleaseVersion /></PropertyGroup></Project>', error: /ProductReleaseVersion.*empty/ },
  { name: 'MSBuild expressions are rejected', props: '<Project><PropertyGroup><ProductReleaseVersion>$(OtherVersion)</ProductReleaseVersion></PropertyGroup></Project>', error: /Invalid project version/ },
  { name: 'ambiguous .NET versions are rejected', props: '<Project><PropertyGroup><ProductReleaseVersion>1.2.3</ProductReleaseVersion><ProductReleaseVersion>2.3.4</ProductReleaseVersion></PropertyGroup></Project>', error: /single literal ProductReleaseVersion/ },
  { name: 'malformed package.json fails explicitly', package: '{invalid', error: /JSON|Invalid object/i },
  { name: 'missing JavaScript version fails explicitly', package: '{}', error: /nonempty version string/ },
  { name: 'numeric JavaScript version fails explicitly', package: '{"version":123}', error: /nonempty version string/ }
];

for (const fixture of projectFixtures) {
  test(fixture.name, async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'channel-version-'));
    try {
      if (fixture.props !== undefined) fs.writeFileSync(path.join(root, 'Directory.Build.props'), fixture.props);
      if (fixture.package !== undefined) fs.writeFileSync(path.join(root, 'package.json'), fixture.package);
      const output = path.join(root, 'output');
      fs.writeFileSync(output, '');
      const args = ['-NoProfile', '-NonInteractive', '-Command', readProjectVersion];
      const options = { cwd: root, encoding: 'utf8', env: { ...process.env, GITHUB_OUTPUT: output } };
      let result = spawnSync('pwsh', args, options);
      if (result.error?.code === 'ENOENT' && process.platform === 'win32') result = spawnSync('powershell.exe', args, options);
      assert.ifError(result.error);
      const contents = fs.readFileSync(output, 'utf8').replace(/^\uFEFF/, '').trim();
      if (fixture.error) {
        assert.notEqual(result.status, 0);
        assert.match(result.stderr, fixture.error);
        assert.equal(contents, '');
      } else {
        assert.equal(result.status, 0, result.stderr);
        assert.equal(contents, fixture.expected ? `value=${fixture.expected}` : '');
        if (fixture.expected) {
          const f = channelFixture({ projectVersion: contents.slice('value='.length), status: 403 });
          await f.run();
          const base = fixture.expected.replace(/[-+].*$/, '');
          assert.deepEqual(f.outputs, { value: `${base}-snapshot.20261203.57` });
          assert.deepEqual(f.calls, []);
        }
      }
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });
}

const verifyPublicationReady = scriptFor('Verify publication readiness', prerelease);
function readinessFixture(overrides = {}) {
  const outputs = {};
  const notices = [];
  const env = {
    BUILD_REQUIRED: 'true', SIGN_REQUIRED: 'true', BUILD_RESULT: 'success', SIGN_RESULT: 'success',
    FTP_TARGETS: '[{"pattern":"*.msi","directory":"/"}]', INSTALLERS: '[{"name":"worker"}]', RUN_ATTEMPT: '2',
    ...overrides
  };
  const core = { setOutput(name, value) { outputs[name] = value; }, notice(message) { notices.push(message); } };
  return { outputs, notices, run: () => verifyPublicationReady({}, {}, core, require, { env }) };
}

test('publication selects the signed artifact after successful configured signing', async () => {
  const f = readinessFixture();
  await f.run();
  assert.deepEqual(f.outputs, { deliverables: 'deliverables-signed-attempt-2' });
  assert.deepEqual(f.notices, []);
});

test('explicitly disabled signing publishes original unsigned artifacts with a notice', async () => {
  const f = readinessFixture({ SIGN_REQUIRED: 'false', SIGN_RESULT: 'skipped' });
  await f.run();
  assert.deepEqual(f.outputs, { deliverables: 'deliverables-unsigned-attempt-2' });
  assert.deepEqual(f.notices, ['Signing is disabled; publishing original unsigned installer deliverables.']);
});

for (const SIGN_RESULT of ['skipped', 'failure', 'cancelled']) {
  test(`required signing result ${SIGN_RESULT} blocks publication instead of falling back`, async () => {
    const f = readinessFixture({ SIGN_RESULT });
    await assert.rejects(f.run(), /Configured signing must succeed/);
    assert.deepEqual(f.outputs, {});
  });
}

test('Docker-only configurations allow intentionally skipped build and signing', async () => {
  const f = readinessFixture({ BUILD_REQUIRED: 'false', SIGN_REQUIRED: 'false', BUILD_RESULT: 'skipped', SIGN_RESULT: 'skipped', FTP_TARGETS: '', INSTALLERS: '[]' });
  await f.run();
  assert.deepEqual(f.outputs, { deliverables: 'deliverables-unsigned-attempt-2' });
});

test('missing required builds and installer-free FTP configurations fail before approval', async () => {
  for (const overrides of [{ BUILD_RESULT: 'skipped' }, { INSTALLERS: '[]' }, { BUILD_REQUIRED: 'false' }]) {
    const f = readinessFixture(overrides);
    await assert.rejects(f.run(), /configured build must succeed|requires a configured installer build/);
    assert.deepEqual(f.outputs, {});
  }
});

test('all channel publishers depend on readiness and use its selected artifact', () => {
  assert.match(prerelease, /ready:\r?\n\s+needs: \[prepare, build, sign\]/);
  assert.match(prerelease, /!contains\(needs\.\*\.result, 'failure'\)/);
  assert.match(prerelease, /!contains\(needs\.\*\.result, 'cancelled'\)/);
  assert.match(prerelease, /nuget:\r?\n\s+needs: ready/);
  assert.match(prerelease, /ftp:\r?\n\s+needs: ready/);
  assert.match(prerelease, /docker:\r?\n\s+needs: \[prepare, ready\]/);
  assert.match(prerelease, /name: \$\{\{ needs\.ready\.outputs\.deliverables \}\}/);
  assert.match(prerelease, /if: inputs\.sign && inputs\.solution/);
});

test('disabling signing skips the complete reusable signing workflow', () => {
  const section = prerelease.split(/^  sign:\r?\n/m)[1].split(/^  ready:/m)[0];
  const condition = section.match(/^    if: (.+)$/m)[1].trim();
  const allowed = new Function('inputs', `return ${condition};`);
  const inputs = { sign: false, solution: 'Product.sln', projects: '[]', installers: '[{"name":"worker"}]' };
  assert.equal(allowed(inputs), false);
  assert.equal(allowed({ ...inputs, sign: true }), true);
});

for (const job of ['nuget', 'ftp', 'docker']) {
  test(`${job} can publish after an intentional signing skip but not failed readiness`, () => {
    const section = prerelease.split(new RegExp(`^  ${job}:\\r?\\n`, 'm'))[1];
    const condition = section.match(/^    if: \$\{\{ (.+) \}\}/m)[1];
    assert.match(condition, /!cancelled\(\)/, 'Explicit status check prevents GitHub skip propagation.');
    const allowed = new Function('cancelled', 'needs', 'inputs', `return ${condition.replace("inputs.ftp-targets", "inputs['ftp-targets']").replace("inputs.package-path", "inputs['package-path']")};`);
    const inputs = { channel: 'snapshot', 'package-path': '*.nupkg', 'ftp-targets': '[{"directory":"/"}]', docker: true };
    const needs = { prepare: { result: 'success' }, ready: { result: 'success' }, sign: { result: 'skipped' } };
    assert.equal(allowed(() => false, needs, inputs), true);
    assert.equal(allowed(() => true, needs, inputs), false);
    for (const result of ['failure', 'skipped', 'cancelled']) {
      assert.equal(allowed(() => false, { ...needs, ready: { result } }, inputs), false);
    }
  });
}

test('installer-only signing proceeds after rebuilding despite skipped binary signing', () => {
  const codesign = fs.readFileSync(path.join(workflowsDirectory, 'codesign.yml'), 'utf8');
  const section = codesign.split(/^  sign-installers:\r?\n/m)[1].split(/^  package-deliverables:/m)[0];
  const condition = section.match(/if: \$\{\{ (.+) \}\}/)[1].replace('needs.rebuild-installers', "needs['rebuild-installers']");
  const allowed = new Function('cancelled', 'needs', `return ${condition};`);
  assert.equal(allowed(() => false, { 'rebuild-installers': { result: 'success' } }), true);
  for (const result of ['skipped', 'failure', 'cancelled']) {
    assert.equal(allowed(() => false, { 'rebuild-installers': { result } }), false);
  }
  assert.equal(allowed(() => true, { 'rebuild-installers': { result: 'success' } }), false);
});

test('Azure signing jobs receive OIDC and the same account configuration', () => {
  const codesign = fs.readFileSync(path.join(workflowsDirectory, 'codesign.yml'), 'utf8');
  for (const job of ['sign-binaries', 'sign-installers']) {
    const section = codesign.split(new RegExp(`^  ${job}:\\r?\\n`, 'm'))[1].split(/^  [a-z-]+:\r?\n/m)[0];
    assert.match(section, /^    runs-on: windows-latest\r?$/m);
    assert.match(section, /id-token: write/);
    assert.match(section, /uses: leosac\/github-actions\/actions\/sign-files@main/);
    for (const variable of ['AZURE_CLIENT_ID', 'AZURE_TENANT_ID', 'AZURE_SUBSCRIPTION_ID', 'AZURE_ARTIFACT_SIGNING_ENDPOINT', 'AZURE_ARTIFACT_SIGNING_ACCOUNT_NAME', 'AZURE_ARTIFACT_SIGNING_CERTIFICATE_PROFILE_NAME']) {
      assert.ok(section.includes(`vars.${variable}`), `${job} must pass ${variable}`);
    }
  }
  for (const source of [codesign, prerelease, workflow]) {
    assert.doesNotMatch(source, /signing-runner/);
  }
  for (const source of [prerelease, workflow]) {
    const section = source.split(/^  sign:\r?\n/m)[1].split(/^  [a-z-]+:\r?\n/m)[0];
    assert.match(section, /id-token: write/);
    assert.match(section, /uses: leosac\/github-actions\/\.github\/workflows\/codesign.yml@main/);
  }
  const action = fs.readFileSync(path.join(__dirname, '..', 'actions', 'sign-files', 'action.yml'), 'utf8');
  assert.match(action, /uses: azure\/login@v3/);
  assert.match(action, /uses: azure\/artifact-signing-action@v2/);
  assert.match(action, /files: \$\{\{ steps\.files\.outputs\.files \}\}/);
  assert.match(action, /timestamp-rfc3161: \$\{\{ inputs\.timestamp-url \}\}/);
  assert.match(action, /exclude-environment-credential: true/);
  assert.match(action, /Get-AuthenticodeSignature -LiteralPath \$file/);
  assert.match(action, /\$signature\.Status -ne 'Valid'/);
  assert.match(action, /\$signature\.TimeStamperCertificate/);
});

test('version stamping is passed to published binaries only when enabled', () => {
  const dotnet = fs.readFileSync(path.join(workflowsDirectory, 'dotnet.yml'), 'utf8');
  const publishStep = dotnet.split('      - name: Publish binaries')[1].split('      - name: Build installers')[0];
  assert.match(publishStep, /version: \$\{\{ inputs\.apply-version && steps\.version\.outputs\.value \|\| '' \}\}/);
});

for (const fixture of [
  { name: 'FTPS uploads a temporary file and renames it without exposing credentials', exit: 0 },
  { name: 'duplicate curl PATH entries select only the first executable', exit: 0, duplicateCurl: true },
  { name: 'plain FTP requires explicit opt-in', exit: 0, plain: 'true' },
  { name: 'FTP transport errors do not report publication success', exit: 18 },
  { name: 'FTP rename errors do not report publication success', exit: 21 },
  { name: 'FTP host URLs are rejected before invoking curl', exit: 0, host: 'ftp://server/path', error: /FTP_HOST must be/ },
  { name: 'invalid FTP ports fail before invoking curl', exit: 0, port: '65536', error: /FTP_PORT must be/ }
]) {
  test(fixture.name, () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'ftp-transport-'));
    try {
      const installer = 'worker 1.2.3.msi';
      fs.writeFileSync(path.join(root, installer), 'installer bytes');
      const mock = path.join(root, 'mock-curl.ps1');
      fs.writeFileSync(mock, '$configuration = ($input | Out-String).Trim()\n[pscustomobject]@{ arguments = @($args); configuration = $configuration } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $env:CURL_CAPTURE\n$global:LASTEXITCODE = [int]$env:CURL_EXIT\n');
      const duplicate = fixture.duplicateCurl ? "[pscustomobject]@{ Source = 'unused-second-curl' }" : '';
      const script = `function Get-Command { param($Name, $CommandType, $ErrorAction) [pscustomobject]@{ Source = $env:CURL_MOCK }; ${duplicate} }\n& $env:FTP_SCRIPT -Directory $env:FTP_TEST_DIR -Targets '[{"pattern":"*.msi","directory":"/snapshots"}]'`;
      const password = 'test"password\\with\nnewline';
      const capture = path.join(root, 'capture.json');
      const env = {
        ...process.env, FTP_HOST: fixture.host || 'ftp.example.test', FTP_USERNAME: 'test-user', FTP_PASSWORD: password,
        FTP_PORT: fixture.port || '21', FTP_ALLOW_PLAIN: fixture.plain || '', FTP_TEST_DIR: root,
        FTP_SCRIPT: path.join(__dirname, '..', 'actions', 'publish-ftp', 'publish-ftp.ps1'),
        CURL_MOCK: mock, CURL_CAPTURE: capture, CURL_EXIT: String(fixture.exit)
      };
      const args = ['-NoProfile', '-NonInteractive', '-Command', script];
      let result = spawnSync('pwsh', args, { encoding: 'utf8', env });
      if (result.error?.code === 'ENOENT' && process.platform === 'win32') result = spawnSync('powershell.exe', args, { encoding: 'utf8', env });
      assert.ifError(result.error);
      if (fixture.error) {
        assert.notEqual(result.status, 0);
        assert.match(result.stderr, fixture.error);
        assert.equal(fs.existsSync(capture), false);
        return;
      }
      const recorded = JSON.parse(fs.readFileSync(capture, 'utf8').replace(/^\uFEFF/, ''));
      const a = recorded.arguments;
      assert.equal(a[0], '--disable');
      assert.deepEqual(a.slice(1, 3), ['--config', '-']);
      assert.equal(a.includes('--ssl-reqd'), fixture.plain !== 'true');
      assert.equal(a.includes('--insecure'), false);
      assert.equal(a[a.indexOf('--url') + 1], 'ftp://ftp.example.test:21/%2fsnapshots/worker%201.2.3.msi.part');
      assert.equal(a[a.indexOf('--upload-file') + 1], path.join(root, installer));
      assert.deepEqual(a.filter((value, index) => a[index - 1] === '--quote'), ['-RNFR /snapshots/worker 1.2.3.msi.part', '-RNTO /snapshots/worker 1.2.3.msi']);
      assert.equal(a.includes('--ftp-create-dirs'), true);
      assert.equal(a.join(' ').includes(password), false);
      assert.equal(recorded.configuration, 'user = "test-user:test\\"password\\\\with\\nnewline"');
      assert.equal(result.stdout.includes(password), false);
      assert.equal(result.stderr.includes(password), false);
      if (fixture.exit) {
        assert.notEqual(result.status, 0);
        assert.match(result.stderr, new RegExp(`curl exit code ${fixture.exit}`));
        assert.doesNotMatch(result.stdout, /Uploaded/);
      } else {
        assert.equal(result.status, 0, result.stderr);
        assert.match(result.stdout, /Uploaded worker 1.2.3.msi to \/snapshots\/worker 1.2.3.msi/);
      }
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });
}

test('real curl completes a passive FTP transfer before renaming the temporary installer', { timeout: 40000 }, async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'ftp-local-'));
  const sockets = new Set();
  const commands = [];
  const bytes = Buffer.from('complete installer content');
  const received = [];
  let dataServer;
  let completed = false;
  const server = net.createServer(socket => {
    sockets.add(socket);
    socket.on('close', () => sockets.delete(socket));
    socket.write('220 Local FTP fixture\r\n');
    let pending = '';
    socket.on('data', chunk => {
      pending += chunk.toString();
      let end;
      while ((end = pending.indexOf('\r\n')) !== -1) {
        const line = pending.slice(0, end);
        pending = pending.slice(end + 2);
        const [command, ...parts] = line.split(' ');
        const argument = parts.join(' ');
        commands.push(command === 'PASS' ? 'PASS' : line);
        if (command === 'USER') socket.write('331 Password required\r\n');
        else if (command === 'PASS') socket.write('230 Logged in\r\n');
        else if (command === 'PWD') socket.write('257 "/"\r\n');
        else if (command === 'CWD') socket.write('250 Directory changed\r\n');
        else if (command === 'TYPE') socket.write('200 Binary mode\r\n');
        else if (command === 'EPSV') {
          dataServer = net.createServer(data => {
            sockets.add(data);
            data.on('data', chunk => received.push(chunk));
            data.on('end', () => {
              completed = true;
              data.end();
              socket.write('226 Transfer complete\r\n');
            });
            data.on('close', () => sockets.delete(data));
          });
          dataServer.listen(0, '127.0.0.1', () => socket.write(`229 Entering Extended Passive Mode (|||${dataServer.address().port}|)\r\n`));
        } else if (command === 'STOR') socket.write('150 Opening data connection\r\n');
        else if (command === 'RNFR') socket.write(completed ? '350 Ready to rename\r\n' : '550 Transfer incomplete\r\n');
        else if (command === 'RNTO') socket.write(argument === '/snapshots/worker.msi' ? '250 Renamed\r\n' : '550 Wrong target\r\n');
        else if (command === 'QUIT') socket.end('221 Goodbye\r\n');
        else socket.write('200 Command accepted\r\n');
      }
    });
  });
  try {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    fs.writeFileSync(path.join(root, 'worker.msi'), bytes);
    const env = {
      ...process.env, FTP_HOST: '127.0.0.1', FTP_PORT: String(server.address().port),
      FTP_USERNAME: 'fixture', FTP_PASSWORD: 'fixture-password', FTP_ALLOW_PLAIN: 'true',
      FTP_TEST_DIR: root, FTP_SCRIPT: path.join(__dirname, '..', 'actions', 'publish-ftp', 'publish-ftp.ps1'),
      NO_PROXY: '127.0.0.1', no_proxy: '127.0.0.1'
    };
    const args = ['-NoProfile', '-NonInteractive', '-Command', '& $env:FTP_SCRIPT -Directory $env:FTP_TEST_DIR -Targets \'[{"pattern":"*.msi","directory":"/snapshots"}]\''];
    const runner = process.platform === 'win32' && spawnSync('pwsh', ['-NoProfile', '-Command', 'exit 0']).error?.code === 'ENOENT' ? 'powershell.exe' : 'pwsh';
    const result = await new Promise((resolve, reject) => {
      const child = spawn(runner, args, { env });
      let stdout = '';
      let stderr = '';
      const timer = setTimeout(() => child.kill(), 30000);
      child.stdout.on('data', chunk => { stdout += chunk; });
      child.stderr.on('data', chunk => { stderr += chunk; });
      child.on('error', error => { clearTimeout(timer); reject(error); });
      child.on('close', status => { clearTimeout(timer); resolve({ status, stdout, stderr }); });
    });
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(Buffer.concat(received), bytes);
    assert.equal(completed, true);
    assert.deepEqual(commands.filter(line => /^RNF[R]|RNTO/.test(line)), ['RNFR /snapshots/worker.msi.part', 'RNTO /snapshots/worker.msi']);
    assert.ok(commands.includes('STOR worker.msi.part'));
    assert.match(result.stdout, /Uploaded worker.msi to \/snapshots\/worker.msi/);
  } finally {
    for (const socket of sockets) socket.destroy();
    if (dataServer) await new Promise(resolve => dataServer.close(resolve));
    await new Promise(resolve => server.close(resolve));
    fs.rmSync(root, { recursive: true, force: true });
  }
});

for (const names of [[], ['CHANGELOG.md'], ['CHANGELOG_FR.md'], ['latestversion'], ['CHANGELOG.md', 'CHANGELOG_FR.md', 'latestversion']]) {
  test(`release FTP includes only existing allowlisted metadata: ${names.join(',') || 'none'}`, () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'ftp-metadata-'));
    try {
      const metadata = path.join(root, 'source');
      fs.mkdirSync(metadata);
      fs.writeFileSync(path.join(root, 'worker.msi'), 'installer');
      for (const name of [...names, 'README.md', 'unrelated.txt']) fs.writeFileSync(path.join(metadata, name), `release ${name}`);
      const script = `$ErrorActionPreference = 'Stop'\n$plan = @(& $env:FTP_SCRIPT -Directory $env:FTP_TEST_DIR -Targets '[{"pattern":"*.msi","directory":"/a"},{"pattern":"*.msi","directory":"/b"}]' -MetadataDirectory $env:FTP_METADATA_DIR -ListOnly)\nConvertTo-Json -InputObject $plan -Compress`;
      const env = { ...process.env, FTP_SCRIPT: path.join(__dirname, '..', 'actions', 'publish-ftp', 'publish-ftp.ps1'), FTP_TEST_DIR: root, FTP_METADATA_DIR: metadata };
      const args = ['-NoProfile', '-NonInteractive', '-Command', script];
      let result = spawnSync('pwsh', args, { encoding: 'utf8', env });
      if (result.error?.code === 'ENOENT' && process.platform === 'win32') result = spawnSync('powershell.exe', args, { encoding: 'utf8', env });
      assert.ifError(result.error);
      assert.equal(result.status, 0, result.stderr);
      const plan = JSON.parse(result.stdout.replace(/^\uFEFF/, ''));
      const expected = ['worker.msi', ...names].flatMap(name => ['/a', '/b'].map(directory => `${directory}/${name}`)).sort();
      assert.deepEqual(plan.map(item => `${item.Directory}/${item.Name}`).sort(), expected);
      for (const item of plan.filter(item => item.Name !== 'worker.msi')) assert.equal(item.File, path.join(metadata, item.Name));
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });
}

test('FTP metadata is wired only for release promotion from its verified commit', () => {
  assert.match(publish, /name: Check out verified release metadata for FTP\r?\n\s+if: inputs\.ftp-targets != ''\r?\n\s+uses: actions\/checkout@v7\.0\.1\r?\n\s+with:\r?\n\s+ref: \$\{\{ inputs\.build-sha \}\}\r?\n\s+path: ftp-release-source\r?\n\s+persist-credentials: false/);
  assert.match(publish, /metadata-directory: ftp-release-source/);
  assert.doesNotMatch(prerelease, /metadata-directory:/);
  const action = fs.readFileSync(path.join(__dirname, '..', 'actions', 'publish-ftp', 'action.yml'), 'utf8');
  assert.match(action, /FTP_METADATA_DIRECTORY: \$\{\{ inputs\.metadata-directory \}\}/);
  assert.match(action, /-MetadataDirectory \$env:FTP_METADATA_DIRECTORY/);
});
