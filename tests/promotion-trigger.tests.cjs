const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const workflowsDirectory = path.join(__dirname, '..', '.github', 'workflows');
const workflow = fs.readFileSync(path.join(workflowsDirectory, 'promote-release.yml'), 'utf8');
const publish = fs.readFileSync(path.join(__dirname, '..', 'actions', 'publish-release', 'action.yml'), 'utf8');
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;

function scriptFor(name) {
  const section = workflow.split(/^      - name: /m).find(value => value.startsWith(`${name}\r\n`) || value.startsWith(`${name}\n`));
  assert.ok(section, `Missing step: ${name}`);
  const script = section.match(/^          script: \|\r?\n((?: {12}[^\r\n]*(?:\r?\n|$)|[ \t]*\r?\n)*)/m);
  assert.ok(script, `Missing script: ${name}`);
  return new AsyncFunction('github', 'context', 'core', 'require', 'process', script[1].replace(/^ {12}/gm, ''));
}

const verifySource = scriptFor('Verify source build and tag');
const verifyProvenance = scriptFor('Verify tag build provenance');

function fixture(eventName = 'workflow_run') {
  const outputs = {};
  const notices = [];
  const calls = [];
  const env = {
    BUILD_RUN_ID: '123', RELEASE_TAG: '', BUILD_SHA: 'commit', BUILD_ATTEMPT: '2',
    BUILD_WORKFLOW: '.github/workflows/build.yml', PROMOTION_ENVIRONMENT: 'publish', PREPARE_ONLY: 'true'
  };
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
  const core = { setOutput(name, value) { outputs[name] = value; }, notice(value) { notices.push(value); }, summary };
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
    outputs, notices, calls, env, context, run, provenance, environment, github,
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
  assert.match(weekly, /\$base-weekly/);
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
