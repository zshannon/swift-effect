import { spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, lstatSync, readFileSync, readdirSync, realpathSync, statSync } from 'node:fs'
import { copyFile, mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { availableParallelism } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { isDeepStrictEqual, parseArgs } from 'node:util'
import pMap from 'p-map'
import lockfile from 'proper-lockfile'

const pkg = realpathSync(import.meta.dirname)
const repo = resolve(pkg, '../..')
const state = join(repo, '.build-storage/apple/swift/effect-lint')
const lintScratch = join(state, 'build-lint')
const lint = join(state, 'bin/effect-lint')
const click = join(repo, 'apps/click/apple')
const editor = join(repo, 'swift/crayon-editor')
const joy = join(repo, 'swift/swift-joy')
const messages = join(repo, 'swift/flick-messages')
// `bun run test:swift` and Click's `test:swift` build the macOS modules here.
const testScratch = join(repo, '.build-storage/apple/swift/workspace')
const clickTestScratch = join(repo, '.build-storage/apple/swift/click')
const clickSources = [
  join(click, 'Click/ClickWorkspacePipeline.swift'),
  join(click, 'Click/RevealWorkspace.swift'),
  join(click, 'ClickTests/ClickWorkspacePipelineTests.swift'),
]
const workspaceSources = [
  ...['Canvas/LiveCapturePipeline', 'Collection/CollectionView', 'Collection/SelectedCanvasLayers', 'WorkspaceGridPipeline',
    'WorkspaceSplit', 'WorkspaceSplitPipeline', 'WorkspacesView'].map(file => join(editor, 'Sources/CrayonEditor', file + '.swift')),
  ...['Snapshots/SnapshotRenderer', 'Snapshots/SnapshotService', 'WorkspacePlacement', 'WorkspaceTree']
    .map(file => join(repo, 'swift/crayon-editor-core/Sources/CrayonEditorCore', file + '.swift')),
  ...['FlickPresentation/FlickFlight', 'Slide/SlideBarShape', 'Slide/SlideInternals', 'Slide/SlidePresentationPhase', 'Slide/SlideSupport']
    .map(file => join(joy, 'Sources/Joy', file + '.swift')),
]
const launcher = join(repo, 'scripts/apple-tools/swift')
const config = join(pkg, 'effect-lint-joy.json')
// swift/swift-effect/.github/workflows/effect-lint-release.yml runs in the public
// repository, which publishes the analyzer under the hash of these trees.
const releases = 'https://github.com/zshannon/swift-effect/releases/download'
const linterSources = ['.github/workflows/effect-lint-release.yml', 'Package.resolved', 'Package.swift',
  'Sources/CIndexStore', 'Sources/EffectSwiftLintCore', 'Sources/effect-lint']
  .map(path => `swift/swift-effect/${path}`)
const core = ['EffectSwiftCore', 'EffectSwiftPipe', 'EffectSwift']
const joyPipelinePaths = /^(?:FlickPresentation\/|(?:Sheet|Slide|Stack)\/Pipeline\/|Sheet\/Systems\/|Stack\/(?:Graph\/|Stack(?:Event|Runtime)\.swift$))/
const joyPipelineSupport = new Set([
  'Slide/SlideActionConfiguration.swift',
  'Slide/SlideActions.swift',
  'Slide/SlideBarShape.swift',
  'Slide/SlideContentDisplacement.swift',
  'Slide/SlideCursorDesign.swift',
  'Slide/SlideDirections.swift',
  'Slide/SlideDragValue.swift',
  'Slide/SlideInternals.swift',
  'Slide/SlidePresentationPhase.swift',
  'Slide/SlideReflection.swift',
  'Slide/SlideSheetHost.swift',
  'Slide/SlideSupport.swift',
  'Slide/SlideTray.swift',
])
const effectSwiftImport = /^[ \t]*(?:@\w+(?:\([^\n]*?\))?[ \t]+)*import[ \t]+(?:\w+[ \t]+)?EffectSwift(?:Core|Pipe|Testing|TCA)?\b/m
const validLaneNames = ['macos', 'workspaces', 'tca', 'joy', 'messages', 'click']
const usage = 'usage: lint-effect.mjs [--after-tests] [--build-from-source] [--update-summaries] [--runner-stats] [--lanes <names>]'
const env = { ...process.env, SWIFT_DETERMINISTIC_HASHING: '1' }
// The index pass replaces these outputs of a module's SwiftPM compile command.
const buildFlags = new Set(['-c', '-cache-compile-job', '-emit-dependencies', '-emit-module', '-emit-objc-header',
  '-enable-batch-mode', '-enable-incremental-file-hashing', '-explicit-module-build', '-incremental',
  '-parseable-output', '-serialize-diagnostics'])
const buildValueFlags = new Set(['-cas-path', '-cas-plugin-path', '-emit-module-path', '-emit-objc-header-path',
  '-index-store-path', '-output-file-map', '-scanner-prefix-map', '-scanner-prefix-map-sdk',
  '-scanner-prefix-map-toolchain'])
const children = new Set()
const manifests = new Map()
let afterTests = false
let buildFromSource = false
let selectedLanes
let stats = false
let update = false
const indexBatchSize = 12
const staleIndex = Symbol('analyzer freshness failure')
const started = performance.now()

try {
  ({ afterTests, buildFromSource, selectedLanes, stats, update } = parseOptions(process.argv.slice(2)))
  await mkdir(state, { recursive: true })
  const unlock = await lockfile.lock(state, {
    lockfilePath: join(state, 'run.lock'),
    onCompromised: error => {
      console.error(`lint-effect: lost the lint lock: ${error.message}`)
      for (const child of children) child.kill('SIGTERM')
      process.exit(2)
    },
    // A cold build holds the lock for minutes; waiters keep retrying. All
    // filesystem work under the lock is asynchronous so heartbeats stay current.
    retries: { factor: 1, maxTimeout: 500, minTimeout: 500, retries: 3600 },
    stale: 60_000,
    update: 5_000,
  })
  try {
    let status = await runLint(false)
    if (status === staleIndex) {
      console.error(`effect-lint: rebuilding ${selectedLanes ? 'selected' : 'every'} lane after a freshness failure`)
      status = await runLint(true)
    }
    process.exitCode = status === staleIndex ? 3 : status
  } finally {
    await unlock()
  }
} catch (error) {
  console.error(`lint-effect: ${error.message}`)
  process.exitCode = 2
}

async function runLint(reset) {
  const toolchain = await readToolchain()
  const swiftPMConfig = join(repo, env.APPLE_BUILD_STORAGE ?? '.build-storage/apple', 'swiftpm/config')
  const configuration = new Set()
  collectFiles(swiftPMConfig, configuration)
  // PATH differs between `bun run` and a direct node invocation; the tools it
  // could select are hashed below by their resolved identities.
  const manifestContext = digest({
    configuration: [...configuration].filter(path => !path.endsWith('/.initialized')).sort()
      .map(path => [path, hashFile(path)]),
    environment: Object.entries(env).filter(([name]) =>
      /^(?:APPLE_|CC$|CFFIXED_USER_HOME$|CPATH$|CXX$|DEVELOPER_DIR$|DYLD_|MACOSX_DEPLOYMENT_TARGET$|SDKROOT$|SWIFT|TOOLCHAINS$|XCRUN_)/.test(name))
      .sort(([left], [right]) => left.localeCompare(right)),
    launcher: ['compiler-cache.mjs', 'storage.mjs', 'swift', 'swift.mjs', 'tuist-install.mjs', 'tuist-release.json',
      'tuist.mjs', 'xcodebuild.mjs']
      .map(name => hashFile(join(dirname(launcher), name))),
    platform: [process.arch, hashFile('/System/Library/CoreServices/SystemVersion.plist')],
    toolchain,
  })
  let lintBinary = buildFromSource ? undefined : await prebuiltLint()
  if (!lintBinary) {
    const status = await buildLint()
    if (status !== 0) return status
    lintBinary = lint
  }

  const lanes = [
    makeLane({
      modules: [...core, 'EffectSwiftTests'], name: 'macos', root: pkg,
      summary: 'effect-summaries-macos.txt', target: 'EffectSwiftTests',
    }),
    makeLane({
      extra: workspaceSources, modules: [...core, 'CrayonEditor', 'CrayonEditorCore', 'Joy'], name: 'workspaces',
      root: editor, summary: 'effect-summaries-workspaces.txt', target: 'CrayonEditor', tested: testScratch,
    }),
    makeLane({
      modules: ['EffectSwiftTCA', 'EffectSwiftTCATests'], name: 'tca', root: pkg, simulator: true,
      summary: 'effect-summaries-tca.txt', target: 'EffectSwiftTCATests',
    }),
    makeLane({
      extra: participatingJoySources(), modules: [...core, 'Joy', 'JoyTests'], name: 'joy', root: joy, simulator: true,
      summary: 'effect-summaries.txt', target: 'JoyTests',
    }),
    makeLane({
      extra: [messages], modules: [...core, 'FlickMessagesFeature', 'FlickMessagesFeatureTests'], name: 'messages',
      root: messages, summary: 'effect-summaries-messages.txt', target: 'FlickMessagesFeatureTests', tested: testScratch,
    }),
    makeLane({
      extra: clickSources, modules: [...core, 'ClickCore', 'ClickTests'], name: 'click',
      root: click, summary: 'effect-summaries-click.txt', target: 'ClickTests', tested: clickTestScratch,
    }),
  ].filter(lane => !selectedLanes || selectedLanes.has(lane.name))
  // This script holds the index flags, so an edit to it indexes every lane again.
  const inputsFor = ({ build, sources }) =>
    buildInputs(build, digest([manifestContext, hashFile(import.meta.filename), sources]))
  const planned = await Promise.all(lanes.map(async lane =>
    ({ inputs: lane.build && await inputsFor(lane), lane })))
  // A lane without a build of its own reads the tests' modules and is always indexed again.
  const dirty = planned.filter(({ inputs, lane }) =>
    reset || !inputs || inputs.digest !== readJSON(lane.stamp)?.digest
      || !existsSync(lane.receipt) || !existsSync(join(lane.index, 'store/v5/units')))
  timing('fingerprints')
  if (dirty.length) {
    const dirtyLanes = dirty.map(({ lane }) => lane)
    await Promise.all(dirtyLanes.flatMap(({ index, receipt, stamp }) => [index, receipt, receipt + '.pending', stamp])
      .map(path => rm(path, { force: true, recursive: true })))
    await mkdir(join(state, 'lanes'), { recursive: true })
    const batches = []
    for (const lane of dirtyLanes) {
      if (lane.build) {
        console.error(`effect-lint: building ${lane.name}`)
        const status = await swiftBuild(lane.build.args, lane.scratch)
        if (status !== 0) return status
      }
      batches.push(...await indexBatches(lane))
    }
    timing('builds')
    const captured = await analyze(['--receipt-mode', 'capture'], dirtyLanes)
    if (captured !== 0) return captured
    const statuses = await pMap(batches, args =>
      launch(['node', join(dirname(launcher), 'swiftc'), ...args], { ...env, APPLE_COMPILATION_CACHE: '0' }),
    { concurrency: availableParallelism() })
    const failed = statuses.find(status => status !== 0)
    if (failed) return failed
    for (const { inputs, lane } of dirty) {
      if (inputs) checkBuildInputs(lane.name, await inputsFor(lane), inputs)
    }
    const sealed = await analyze(['--receipt-mode', 'seal'], dirtyLanes)
    if (sealed !== 0) return sealed
    await Promise.all(dirty.filter(({ inputs }) => inputs).map(({ inputs, lane }) => writeJSON(lane.stamp, inputs)))
  }
  timing('index')

  if (update) {
    const status = await analyze(lane => ['--summaries', lane.summary])
    if (status !== 0) return status
  }
  const status = await analyze(lane => ['--verify-summaries', lane.summary, '--stats'])
  timing('analysis')
  return status

  async function analyze(extra, selected = lanes) {
    let status
    try {
      status = await runBatch(lintBinary, selected, extra)
    } catch (error) {
      if (lintBinary === lint) throw error
      console.error(`effect-lint: cannot launch the prebuilt analyzer (${error.message}); building it from source`)
      await rm(dirname(lintBinary), { force: true, recursive: true })
      status = await buildLint()
      if (status !== 0) return status
      lintBinary = lint
      status = await runBatch(lintBinary, selected, extra)
    }
    // Only the analyzer's exit 3 means that a rebuild can restore freshness.
    return status === 3 ? staleIndex : status
  }

  async function buildLint() {
    const binaryStamp = join(state, 'bin/lint-binary.json')
    const binaryPrevious = readJSON(binaryStamp)
    const host = {
      args: ['--package-path', pkg, '--force-resolved-versions', '--sdk', toolchain.macos,
        '--configuration', 'release', '--product', 'effect-lint'],
      root: pkg,
      target: 'effect-lint',
    }
    const binaryInputs = await buildInputs(host, manifestContext)
    const binaryMatches = binaryPrevious && optionalHash(lint) === binaryPrevious.binary
    if (!binaryMatches || binaryPrevious.inputs.digest !== binaryInputs.digest) {
      console.error('effect-lint: building host executable')
      const previous = binaryMatches ? binaryPrevious.inputs : readJSON(binaryStamp + '.pending')
      if (previous?.digest !== binaryInputs.digest &&
          !canIncrement(previous, binaryInputs)) {
        await Promise.all(['arm64-apple-macosx/release', 'release', 'release.yaml'].map(name =>
          rm(join(lintScratch, name), { force: true, recursive: true })))
      }
      await rm(binaryStamp, { force: true })
      await writeJSON(binaryStamp + '.pending', binaryInputs)
      const status = await swiftBuild(host.args, lintScratch)
      if (status !== 0) return status
      checkBuildInputs('host', await buildInputs(host, manifestContext), binaryInputs)
      await copyFile(join(lintScratch, 'release/effect-lint'), lint + '.tmp')
      await rename(lint + '.tmp', lint)
      await writeJSON(binaryStamp, { binary: hashFile(lint), inputs: binaryInputs })
      await rm(binaryStamp + '.pending', { force: true })
    }
    timing('host (source)')
    return 0
  }

  function makeLane({ extra = [], modules, name, root, simulator = false, summary, target, tested }) {
    const index = join(state, 'index', name)
    const receipt = join(state, 'lanes', `${name}.receipt.json`)
    const prebuilt = afterTests && tested
    const sources = [pkg, ...extra]
    const sdk = simulator
      ? ['--sdk', toolchain.simulator, '--triple', 'arm64-apple-ios18.0-simulator'] : ['--sdk', toolchain.macos]
    return {
      build: prebuilt ? undefined : {
        args: ['--package-path', root, '--force-resolved-versions', ...sdk, '--target', target], root, target,
      },
      index,
      lintArgs: [
        '--swift', toolchain.swift, '--config', config, '--index-store', join(index, 'store'), '--receipt', receipt,
        ...sources.flatMap(path => ['--source-root', path]),
        ...modules.flatMap(module => ['--module', module]),
      ],
      modules,
      name,
      receipt,
      scratch: prebuilt || join(state, 'build', name),
      sources,
      stamp: join(state, 'lanes', `${name}.build.json`),
      summary: join(pkg, summary),
      triple: simulator ? 'arm64-apple-ios18.0-simulator' : 'arm64-apple-macosx',
    }
  }
}

// SwiftPM's llbuild manifest holds the exact command that built each module.
function compileCommands({ scratch, triple }) {
  const manifest = join(scratch, 'debug.yaml')
  if (!existsSync(manifest)) throw new Error(`no debug build in ${scratch}; run its test:swift first`)
  const commands = new Map()
  const suffix = `-${triple}-debug.module":`
  let module
  for (const line of readFileSync(manifest, 'utf8').split('\n')) {
    if (line.startsWith('  "C.')) module = line.endsWith(suffix) ? line.slice('  "C.'.length, -suffix.length) : undefined
    else if (module && line.startsWith('    args: ')) commands.set(module, JSON.parse(line.slice('    args: '.length)))
  }
  return commands
}

// A compiler-cache hit replays a module's objects without its index data. An
// uncached pass over just the lane's files, without code generation, indexes them
// in seconds against the modules that were already built.
async function indexBatches(lane) {
  const { index, modules, name, sources } = lane
  const commands = compileCommands(lane)
  await mkdir(index, { recursive: true })
  const batches = []
  for (const module of modules) {
    const command = commands.get(module)
    if (!command) throw new Error(`the ${name} lane's build has no module ${module}`)
    const args = command.slice(1).filter((arg, position, all) =>
      !buildFlags.has(arg) && !buildValueFlags.has(arg) && !buildValueFlags.has(all[position - 1]))
    const files = readFileSync(args.find(arg => arg.startsWith('@')).slice(1), 'utf8').split('\n')
      .filter(file => sources.some(source => file === source || file.startsWith(source + '/')))
    for (let start = 0; start < files.length; start += indexBatchSize) {
      const batch = files.slice(start, start + indexBatchSize)
      const outputs = join(index, `${module}-${start}.json`)
      await writeJSON(outputs, Object.fromEntries(batch.map(file =>
        [file, { 'index-data': '/dev/null', 'index-unit-output-path': file + '.o' }])))
      batches.push([
        ...args, '-index-file', ...batch.flatMap(file => ['-index-file-path', file]), '-output-file-map', outputs,
        // Locals let the index resolve local functions, closures, and the values a pipe body binds.
        '-index-store-path', join(index, 'store'), '-index-include-locals', '-index-ignore-system-modules',
        // Macro-generated conformances only get their witnesses, and so their index relations, during SILGen.
        '-suppress-warnings', '-Xfrontend', '-emit-silgen',
      ])
    }
  }
  return batches
}

// A clean checkout of the linter sources runs the analyzer that the public
// repository released under the hash of their trees. Local edits, an unpublished hash, or a failed
// download build it from source instead.
async function prebuiltLint() {
  const changes = spawnSync('git', ['--no-optional-locks', 'status', '--porcelain', '--untracked-files=all', '--', ...linterSources], { cwd: repo })
  if (changes.status !== 0 || changes.stdout.length) return
  // A failed rev-parse still echoes its arguments, so only a clean exit names the trees.
  const trees = spawnSync('git', ['rev-parse', ...linterSources.map(path => `HEAD:${path}`)], { cwd: repo })
  if (trees.status !== 0) return
  const key = createHash('sha256').update(trees.stdout).digest('hex')
  const binary = join(state, 'prebuilt', key, 'effect-lint')
  if (lstatSync(dirname(binary), { throwIfNoEntry: false })) {
    if (isExecutableFile(binary)) {
      timing('host (cache-hit)')
      return binary
    }
    await rm(dirname(binary), { force: true, recursive: true })
    console.error('effect-lint: invalid cached analyzer; building it from source')
    return
  }
  const download = await mkdtemp(join(state, 'download-'))
  try {
    const response = await fetch(`${releases}/effect-lint-${key}/effect-lint.artifactbundle.zip`,
      { signal: AbortSignal.timeout(30_000) })
    if (response.status === 404) return
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    const archive = join(download, 'effect-lint.artifactbundle.zip')
    await writeFile(archive, Buffer.from(await response.arrayBuffer()))
    if (await launch(['/usr/bin/ditto', '-x', '-k', archive, download], env)) throw new Error('cannot unpack the release')
    const unpacked = join(download, 'effect-lint.artifactbundle')
    const release = readJSON(join(unpacked, 'info.json'))?.artifacts?.['effect-lint']
    if (release?.version !== key || !isExecutableFile(join(unpacked, 'effect-lint'))) {
      throw new Error(`the release is not effect-lint ${key}`)
    }
    await mkdir(join(state, 'prebuilt'), { recursive: true })
    await rename(unpacked, dirname(binary))
    console.error(`effect-lint: downloaded the prebuilt analyzer ${key.slice(0, 12)}`)
    timing('host (downloaded)')
    return binary
  } catch (error) {
    console.error(`effect-lint: prebuilt analyzer unavailable (${error.message}); building it from source`)
  } finally {
    await rm(download, { force: true, recursive: true })
  }
}

function isExecutableFile(path) {
  const stat = lstatSync(path, { throwIfNoEntry: false })
  return stat?.isFile() && (stat.mode & 0o111) !== 0
}

function participatingJoySources() {
  const sources = join(joy, 'Sources/Joy')
  const tests = join(joy, 'Tests/JoyTests')
  const candidates = new Set()
  collectFiles(sources, candidates)
  collectFiles(tests, candidates)
  return [...candidates].filter(path => path.endsWith('.swift') &&
    ((path.startsWith(sources + '/') && (
      joyPipelinePaths.test(path.slice(sources.length + 1)) || joyPipelineSupport.has(path.slice(sources.length + 1))
    )) || effectSwiftImport.test(readFileSync(path, 'utf8')))).sort()
}

async function readToolchain() {
  // xcode-select checks the active developer directory, including global changes.
  // Resolve SDK and compiler locations through xcrun only when that selection
  // or the installed version/SDK aliases change.
  const developer = realpathSync(metadata('/usr/bin/xcode-select', '-p'))
  const sdkDirectories = ['MacOSX', 'iPhoneSimulator'].map(platform =>
    join(developer, 'Platforms', platform + '.platform', 'Developer/SDKs'))
  const selection = digest([
    developer, env.DEVELOPER_DIR, env.TOOLCHAINS, env.SDKROOT, env.XCRUN_TOOLCHAIN_PATH,
    hashFile(join(developer, '../version.plist')), hashFile(join(developer, '../Info.plist')),
    ...[join(developer, 'Toolchains'), ...sdkDirectories].map(path =>
      readdirSync(path).sort().map(name => [name, realpathSync(join(path, name))])),
  ])
  const cachePath = join(state, 'toolchain.json')
  let toolchain = readJSON(cachePath)
  let changed = false
  if (toolchain?.selection !== selection || ![toolchain.swift, toolchain.macos, toolchain.simulator].every(existsSync)) {
    toolchain = {
      files: {},
      macos: metadata('/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-path'),
      selection,
      simulator: metadata('/usr/bin/xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'),
      swift: metadata('/usr/bin/xcrun', '--find', 'swift'),
    }
    changed = true
  }
  // The compiler binaries are large; rehash one only when its file identity changes.
  const files = toolchain.files ?? {}
  const identify = file => {
    const path = realpathSync(file)
    const { ctimeMs, dev, ino, mtimeMs, size } = statSync(path)
    const identity = [ctimeMs, dev, ino, mtimeMs, size]
    if (!isDeepStrictEqual(files[path]?.identity, identity)) {
      files[path] = { hash: hashFile(path), identity }
      changed = true
    }
    return [path, files[path].hash]
  }
  const bin = dirname(toolchain.swift)
  const compiler = [
    ...['swift', 'swift-package', 'swift-driver'].map(file => join(bin, file)),
    join(bin, '../lib/libIndexStore.dylib'),
  ].map(identify)
  if (changed) await writeJSON(cachePath, { ...toolchain, files })
  return {
    compiler,
    macos: toolchain.macos,
    sdks: [toolchain.macos, toolchain.simulator].map(path =>
      [realpathSync(path), hashFile(join(path, 'SDKSettings.json'))]),
    selection,
    simulator: toolchain.simulator,
    swift: toolchain.swift,
  }
}

async function buildInputs(build, context) {
  const packagePaths = new Set()
  const roots = new Set()
  const visited = new Set()
  const metadataFiles = new Set()
  await visitPackage(build.root)
  await visitTarget(build.root, build.target)
  for (const path of packagePaths) {
    for (const file of manifestFiles(path)) metadataFiles.add(file)
    metadataFiles.add(join(path, 'Package.resolved'))
    collectFiles(join(path, '.swiftpm/configuration'), metadataFiles)
  }
  context = digest({ args: build.args, context,
    metadata: [...metadataFiles].sort().map(file => [file, optionalHash(file)]) })
  const sourceFiles = new Set()
  for (const root of roots) collectFiles(root, sourceFiles)
  const files = [...sourceFiles].sort().map(file => [file, hashFile(file), statSync(file).mtimeMs])
  return { context, digest: digest([context, files]), files }

  async function visitPackage(path) {
    if (packagePaths.has(path)) return
    packagePaths.add(path)
    const manifest = await readManifest(path, context)
    for (const dependency of localDependencies(manifest)) await visitPackage(dependency.path)
  }

  async function visitTarget(path, name) {
    const key = join(path, name)
    if (visited.has(key)) return
    visited.add(key)
    const manifest = await readManifest(path, context)
    const target = manifest.targets.find(target => target.name === name)
    if (!target) throw new Error(`missing SwiftPM target ${name} in ${path}`)
    if (target.pluginUsages?.length) throw new Error(`cannot fingerprint build-tool plugins for ${name}`)
    const fallback = target.type === 'test' ? ['Tests', 'Sources', 'Source', 'src', 'srcs']
      : target.type === 'plugin' ? ['Plugins'] : ['Sources', 'Source', 'src', 'srcs']
    const root = target.path != null ? resolve(path, target.path)
      : fallback.map(group => join(path, group, name)).find(existsSync)
        ?? (manifest.targets.length === 1 ? fallback.map(group => join(path, group)).find(existsSync) : undefined)
    if (!root) throw new Error(`cannot locate source directory for ${name} in ${path}`)
    // Include the whole target directory so new sources, headers and resources
    // invalidate the input list even when they were absent from the last build.
    roots.add(root)
    for (const dependency of target.dependencies) {
      if (dependency.target || dependency.byName && manifest.targets.some(target => target.name === dependency.byName[0])) {
        await visitTarget(path, (dependency.target ?? dependency.byName)[0])
      } else if (dependency.product || dependency.byName) {
        const [product, identity] = dependency.product ?? [dependency.byName[0], null]
        for (const local of localDependencies(manifest)) {
          if (identity && ![local.identity, local.nameForTargetDependencyResolutionOnly?.toLowerCase()].includes(identity.toLowerCase())) continue
          const localManifest = await readManifest(local.path, context)
          if (!identity && !localManifest.products.some(candidate => candidate.name === product)) continue
          for (const target of productTargets(localManifest, product)) await visitTarget(local.path, target)
        }
      } else {
        throw new Error(`unknown SwiftPM dependency kind in ${name}`)
      }
    }
  }
}

function readManifest(path, context) {
  const key = digest([path, context, manifestFiles(path).map(file => [file, hashFile(file)])])
  if (!manifests.has(key)) manifests.set(key, load())
  return manifests.get(key)

  async function load() {
    const directory = join(state, 'manifests')
    await mkdir(directory, { recursive: true })
    const destination = join(directory, key + '.json')
    const cached = readJSON(destination)
    if (cached) return cached
    const manifest = JSON.parse(await output(
      ['node', launcher, 'package', '--package-path', path, '--scratch-path', directory, 'dump-package'], env,
    ))
    await writeJSON(destination, manifest)
    return manifest
  }
}

function localDependencies(manifest) {
  return manifest.dependencies.flatMap(dependency => dependency.fileSystem ?? [])
}

function productTargets(manifest, name) {
  const product = manifest.products.find(product => product.name === name)
  if (!product) throw new Error(`missing SwiftPM product ${name} in ${manifest.name}`)
  return product.targets
}

function manifestFiles(path) {
  return readdirSync(path).filter(name => /^Package(?:@swift-[\d.]+)?\.swift$/.test(name)).sort()
    .map(name => join(path, name))
}

function collectFiles(path, files, ancestors = new Set()) {
  if (!existsSync(path)) return
  if (!statSync(path).isDirectory()) {
    files.add(path)
    return
  }
  const physicalPath = realpathSync(path)
  if (ancestors.has(physicalPath)) throw new Error(`cyclic symlink in build inputs: ${path}`)
  ancestors.add(physicalPath)
  for (const name of readdirSync(path)) {
    if (!['.build', '.git'].includes(name)) collectFiles(join(path, name), files, ancestors)
  }
  ancestors.delete(physicalPath)
}

function canIncrement(previous, current) {
  if (!previous || previous.context !== current.context || previous.files.length !== current.files.length) return false
  // Unchanged bytes keep their products valid whatever their timestamp; only
  // edits to Swift files may rely on SwiftPM's timestamp-driven rebuild.
  return current.files.every(([path, hash, time], index) => {
    const [oldPath, oldHash, oldTime] = previous.files[index]
    return path === oldPath && (hash === oldHash || (path.endsWith('.swift') && time > oldTime))
  })
}

function checkBuildInputs(name, current, expected) {
  if (current.digest !== expected.digest) {
    throw new Error(`inputs changed during the ${name} build; run the linter again`)
  }
}

function swiftBuild(args, scratch) {
  return launch(['node', launcher, 'build', '--scratch-path', scratch, ...args], env)
}

function runBatch(binary, lanes, extra) {
  return launch([binary, '--batch', JSON.stringify(lanes.map(lane =>
    lane.lintArgs.concat(typeof extra === 'function' ? extra(lane) : extra)))], env)
}

function launch(command, environment) {
  return new Promise((resolve, reject) => {
    const child = spawn(command[0], command.slice(1), { cwd: repo, env: environment, stdio: 'inherit' })
    children.add(child)
    child.on('error', error => {
      children.delete(child)
      reject(error)
    })
    child.on('exit', code => {
      children.delete(child)
      resolve(code ?? 2)
    })
  })
}

function output(command, environment) {
  return new Promise((resolve, reject) => {
    const child = spawn(command[0], command.slice(1), { cwd: repo, env: environment, stdio: ['ignore', 'pipe', 'inherit'] })
    const chunks = []
    children.add(child)
    child.stdout.on('data', chunk => chunks.push(chunk))
    child.on('error', reject)
    child.on('close', code => {
      children.delete(child)
      if (code === 0) resolve(Buffer.concat(chunks).toString('utf8'))
      else reject(new Error(`${command.join(' ')} exited ${code}`))
    })
  })
}

function metadata(tool, ...args) {
  const task = spawnSync(tool, args, { cwd: repo, encoding: 'utf8', env, stdio: ['ignore', 'pipe', 'inherit'] })
  if (task.status !== 0) throw new Error(`${tool} ${args.join(' ')} exited ${task.status}`)
  return task.stdout.trim()
}

function digest(value) {
  return createHash('sha256').update(JSON.stringify(value)).digest('hex')
}

function hashFile(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex')
}

function optionalHash(path) {
  return existsSync(path) ? hashFile(path) : null
}

function readJSON(path) {
  try {
    return JSON.parse(readFileSync(path, 'utf8'))
  } catch (error) {
    if (error.code !== 'ENOENT' && !(error instanceof SyntaxError)) throw error
    return undefined
  }
}

async function writeJSON(path, value) {
  await mkdir(dirname(path), { recursive: true })
  await writeFile(path + '.tmp', JSON.stringify(value))
  await rename(path + '.tmp', path)
}

function parseOptions(argv) {
  let values
  const args = argv[0] === '--' ? argv.slice(1) : argv
  try {
    ({ values } = parseArgs({
      allowPositionals: false,
      args,
      options: {
        'after-tests': { default: false, type: 'boolean' },
        'build-from-source': { default: false, type: 'boolean' },
        lanes: { multiple: true, type: 'string' },
        'runner-stats': { default: false, type: 'boolean' },
        'update-summaries': { default: false, type: 'boolean' },
      },
      strict: true,
    }))
  } catch (error) {
    if (error.code === 'ERR_PARSE_ARGS_INVALID_OPTION_VALUE' && error.message?.includes('--lanes')) {
      throw new Error(`--lanes requires a comma-separated list of lanes (${validLaneNames.join(', ')})`)
    }
    throw new Error(usage)
  }
  let lanes
  if (values.lanes) {
    const names = values.lanes.flatMap(value => value.split(',').map(name => name.trim()))
    if (!names.length || names.some(name => !name)) {
      throw new Error(`--lanes requires a non-empty comma-separated list of lanes (${validLaneNames.join(', ')})`)
    }
    const unknown = names.filter(name => !validLaneNames.includes(name))
    if (unknown.length) {
      throw new Error(`unknown lane(s): ${unknown.join(', ')} (valid: ${validLaneNames.join(', ')})`)
    }
    lanes = new Set(names)
  }
  return {
    afterTests: values['after-tests'],
    buildFromSource: values['build-from-source'],
    selectedLanes: lanes,
    stats: values['runner-stats'],
    update: values['update-summaries'],
  }
}

function timing(phase) {
  if (stats) console.error(`effect-lint: ${phase} ${(performance.now() - started).toFixed(1)} ms elapsed`)
}
