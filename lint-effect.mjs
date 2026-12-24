import { spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, lstatSync, readFileSync, readdirSync, realpathSync, statSync } from 'node:fs'
import { copyFile, mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { isDeepStrictEqual, parseArgs } from 'node:util'
import lockfile from 'proper-lockfile'

const pkg = realpathSync(import.meta.dirname)
const repo = resolve(pkg, '../..')
const state = join(repo, '.build-storage/apple/swift/effect-lint')
// One SwiftPM scratch holds the checkouts, the release analyzer and every
// indexed debug build, so dependencies are cloned and host tools built once.
const scratch = join(state, 'build')
const lint = join(state, 'bin/effect-lint')
const click = join(repo, 'apps/click/apple')
const clickScratch = join(state, 'build-click')
const editor = join(repo, 'swift/crayon-editor')
const joy = join(repo, 'swift/swift-joy')
const messages = join(repo, 'swift/flick-messages')
const clickSources = [
  join(click, 'Click/ClickWorkspacePipeline.swift'),
  join(click, 'Click/RevealWorkspace.swift'),
  join(click, 'ClickTests/ClickWorkspacePipelineTests.swift'),
]
const workspaceSources = [
  ...['Canvas/LiveCapturePipeline', 'Collection/CollectionView', 'WorkspaceGridPipeline', 'WorkspaceSplit',
    'WorkspaceSplitPipeline'].map(file => join(editor, 'Sources/CrayonEditor', file + '.swift')),
  ...['Snapshots/SnapshotRenderer', 'Snapshots/SnapshotService', 'WorkspacePlacement']
    .map(file => join(repo, 'swift/crayon-editor-core/Sources/CrayonEditorCore', file + '.swift')),
  ...['FlickPresentation/FlickFlight', 'Slide/SlideBarShape', 'Slide/SlideInternals', 'Slide/SlideSupport']
    .map(file => join(joy, 'Sources/Joy', file + '.swift')),
]
const launcher = join(repo, 'scripts/apple-tools/swift')
const workspaceLock = join(repo, 'swift/packages.xcworkspace/xcshareddata/swiftpm/Package.resolved')
const config = join(pkg, 'effect-lint-joy.json')
// .github/workflows/effect-lint-release.yml publishes the analyzer under the hash of these trees.
const artifacts = 'https://artifacts.flick.fyi/tools/effect-lint'
const linterSources = ['Package.resolved', 'Package.swift', 'Sources/CIndexStore', 'Sources/EffectSwiftLintCore', 'Sources/effect-lint']
  .map(path => `swift/swift-effect/${path}`)
const workspace = join(state, 'lint.xcworkspace')
const workspaceData = '<Workspace version="1.0"><FileRef location="group:../../../../swift/swift-effect"></FileRef>'
  + '<FileRef location="group:../../../../swift/swift-joy"></FileRef>'
  + '<FileRef location="group:../../../../swift/crayon-editor"></FileRef>'
  + '<FileRef location="group:../../../../swift/flick-messages"></FileRef></Workspace>\n'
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
const usage = 'usage: lint-effect.mjs [--build-from-source] [--update-summaries] [--runner-stats] [--lanes <names>]'
const env = { ...process.env, SWIFT_DETERMINISTIC_HASHING: '1' }
const buildEnv = { ...env, APPLE_COMPILATION_CACHE: '0' }
const children = new Set()
const manifests = new Map()
let buildFromSource = false
let selectedLanes
let stats = false
let update = false
const staleIndex = Symbol('analyzer freshness failure')
const started = performance.now()

try {
  ({ buildFromSource, selectedLanes, stats, update } = parseOptions(process.argv.slice(2)))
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
    environment: Object.entries(buildEnv).filter(([name]) =>
      /^(?:APPLE_|CC$|CFFIXED_USER_HOME$|CPATH$|CXX$|DEVELOPER_DIR$|DYLD_|MACOSX_DEPLOYMENT_TARGET$|SDKROOT$|SWIFT|TOOLCHAINS$|XCRUN_)/.test(name))
      .sort(([left], [right]) => left.localeCompare(right)),
    launcher: ['compiler-cache.mjs', 'storage.mjs', 'swift', 'swift.mjs', 'tuist-install.mjs', 'tuist-release.json',
      'tuist.mjs', 'xcodebuild.mjs']
      .map(name => hashFile(join(dirname(launcher), name))),
    platform: [process.arch, hashFile('/System/Library/CoreServices/SystemVersion.plist')],
    toolchain,
  })
  const common = ['--package-path', pkg, '--multiroot-data-file', workspace, '--force-resolved-versions']
  // Locals let the index resolve local functions, closures, and the values a pipe body binds.
  const indexed = ['--enable-index-store', '-Xswiftc', '-index-include-locals']

  let lintBinary = buildFromSource ? undefined : await prebuiltLint()
  if (!lintBinary) {
    const status = await buildLint()
    if (status !== 0) return status
    lintBinary = lint
  }

  const macos = makeUnit({
    args: [...common, '--sdk', toolchain.macos, ...indexed],
    name: 'macos',
    targets: [[pkg, 'EffectSwiftTests'], [editor, 'CrayonEditor'], [messages, 'FlickMessagesFeatureTests']],
    triple: 'arm64-apple-macosx',
  })
  const ios = makeUnit({
    args: [...common, '--sdk', toolchain.simulator, '--triple', 'arm64-apple-ios18.0-simulator', ...indexed],
    name: 'ios',
    targets: [[pkg, 'EffectSwiftTCATests'], [joy, 'JoyTests']],
    triple: 'arm64-apple-ios-simulator',
  })
  const clickUnit = makeUnit({
    args: ['--package-path', click, '--force-resolved-versions', '--sdk', toolchain.macos, ...indexed],
    lock: join(click, 'Package.resolved'),
    name: 'click',
    packages: [click],
    scratchPath: clickScratch,
    selected: file => clickSources.includes(file),
    targets: [[click, 'ClickTests']],
    triple: 'arm64-apple-macosx',
  })
  const joySources = !selectedLanes || selectedLanes.has('joy') || selectedLanes.has('tca') ? participatingJoySources() : []
  const allLanes = [
    makeLane({ modules: [...core, 'EffectSwiftTests'], name: 'macos', summary: 'effect-summaries-macos.txt', unit: macos }),
    makeLane({
      extra: workspaceSources, modules: [...core, 'CrayonEditor', 'CrayonEditorCore', 'Joy'],
      name: 'workspaces', summary: 'effect-summaries-workspaces.txt', unit: macos,
    }),
    makeLane({ modules: ['EffectSwiftTCA', 'EffectSwiftTCATests'], name: 'tca', summary: 'effect-summaries-tca.txt', unit: ios }),
    makeLane({ extra: joySources, modules: [...core, 'Joy', 'JoyTests'], name: 'joy', summary: 'effect-summaries.txt', unit: ios }),
    makeLane({
      extra: [messages], modules: [...core, 'FlickMessagesFeature', 'FlickMessagesFeatureTests'],
      name: 'messages', summary: 'effect-summaries-messages.txt', unit: macos,
    }),
    makeLane({
      extra: clickSources, modules: [...core, 'ClickCore', 'ClickTests'],
      name: 'click', summary: 'effect-summaries-click.txt', unit: clickUnit,
    }),
  ]
  const lanes = selectedLanes ? allLanes.filter(lane => selectedLanes.has(lane.name)) : allLanes
  const activeUnits = [macos, ios, clickUnit].filter(unit => lanes.some(lane => lane.unit === unit))
  if (activeUnits.some(unit => unit !== clickUnit)) await ensureWorkspace()
  const contextFor = unit => digest([
    manifestContext,
    unit === ios ? joySources : unit === clickUnit ? clickSources : workspaceSources,
  ])
  const planned = await Promise.all(activeUnits.map(async unit => ({
    inputs: await buildInputs(unit, contextFor(unit)), previous: readJSON(unit.stamp), unit,
  })))
  // A lane without its sealed receipt or index store cannot be proven fresh.
  const broken = new Set(lanes.filter(lane => !existsSync(join(lane.unit.index, 'v5/units')) || !readJSON(lane.receipt)).map(lane => lane.unit))
  const dirty = planned.filter(({ inputs, previous, unit }) => reset || broken.has(unit) || inputs.digest !== previous?.digest)
  timing('fingerprints')
  if (dirty.length) {
    const builds = []
    const resetScratches = new Set()
    const dirtyScratches = new Set(dirty.map(({ unit }) => unit.scratchPath))
    for (const scratchPath of dirtyScratches) {
      const groupDirty = dirty.filter(({ unit }) => unit.scratchPath === scratchPath)
      const groupPlanned = planned.filter(({ unit }) => unit.scratchPath === scratchPath)
      const groupIncremental = !reset && groupDirty.every(({ inputs, previous, unit }) =>
        !broken.has(unit) && canIncrement(previous, inputs, file => unit.selected(file)))
      if (groupIncremental) {
        for (const entry of groupDirty) builds.push({ ...entry, incremental: true })
      } else {
        resetScratches.add(scratchPath)
        // Units in the same scratch share host tools and llbuild state, so a reset rebuilds that group.
        for (const entry of groupPlanned) builds.push({ ...entry, incremental: false })
      }
    }
    const allUnits = [macos, ios, clickUnit]
    const invalidatedUnits = new Set(builds.map(({ unit }) => unit))
    for (const scratchPath of resetScratches) {
      await resetBuild(scratchPath)
      for (const unit of allUnits) {
        if (unit.scratchPath === scratchPath) invalidatedUnits.add(unit)
      }
      await Promise.all(
        allLanes.filter(lane => lane.unit.scratchPath === scratchPath)
          .flatMap(lane => [lane.receipt, lane.receipt + '.pending'])
          .map(path => rm(path, { force: true }))
      )
    }
    await Promise.all([
      ...[...invalidatedUnits].map(unit => rm(unit.stamp, { force: true })),
      ...allLanes
        .filter(lane => invalidatedUnits.has(lane.unit) && !lanes.includes(lane))
        .flatMap(lane => [lane.receipt, lane.receipt + '.pending'])
        .map(path => rm(path, { force: true })),
    ])
    await mkdir(join(state, 'lanes'), { recursive: true })
    // Units share index stores with host tools, so every lane is captured and
    // resealed around any build; unchanged units keep their prior receipts.
    const captured = await analyze(['--receipt-mode', 'capture'])
    if (captured !== 0) return captured
    for (const { incremental, unit } of builds) {
      for (const [, target] of unit.targets) {
        console.error(`effect-lint: building ${unit.name} ${target}${incremental ? ' incrementally' : ''}`)
        const status = await swiftBuild([...unit.args, '--target', target], buildEnv, unit.scratchPath)
        if (status !== 0) return status
      }
    }
    await Promise.all(builds.map(({ inputs, unit }) =>
      checkBuildInputs(unit, contextFor(unit), inputs)))
    const sealed = await analyze(['--receipt-mode', 'seal'])
    if (sealed !== 0) return sealed
    await Promise.all(builds.map(({ inputs, unit }) => writeJSON(unit.stamp, inputs)))
  }
  timing('builds')

  if (update) {
    const status = await analyze(lane => ['--summaries', lane.summary])
    if (status !== 0) return status
  }
  const status = await analyze(lane => ['--verify-summaries', lane.summary, '--stats'])
  timing('analysis')
  return status

  async function analyze(extra) {
    let status
    try {
      status = await runBatch(lintBinary, lanes, extra)
    } catch (error) {
      if (lintBinary === lint) throw error
      console.error(`effect-lint: cannot launch the prebuilt analyzer (${error.message}); building it from source`)
      await rm(dirname(lintBinary), { force: true, recursive: true })
      status = await buildLint()
      if (status !== 0) return status
      lintBinary = lint
      status = await runBatch(lintBinary, lanes, extra)
    }
    // Only the analyzer's exit 3 means that a rebuild can restore freshness.
    return status === 3 ? staleIndex : status
  }

  async function buildLint() {
    const binaryStamp = join(state, 'bin/lint-binary.json')
    const binaryPrevious = readJSON(binaryStamp)
    const host = {
      args: [...common, '--sdk', toolchain.macos, '--configuration', 'release', '--product', 'effect-lint'],
      targets: [[pkg, 'effect-lint']],
    }
    const hostContext = env.APPLE_COMPILATION_CACHE === undefined
      ? manifestContext : digest([manifestContext, env.APPLE_COMPILATION_CACHE])
    const binaryInputs = await buildInputs(host, hostContext)
    const binaryMatches = binaryPrevious && optionalHash(lint) === binaryPrevious.binary
    if (!binaryMatches || binaryPrevious.inputs.digest !== binaryInputs.digest) {
      console.error('effect-lint: building host executable')
      const previous = binaryMatches ? binaryPrevious.inputs : readJSON(binaryStamp + '.pending')
      if (previous?.digest !== binaryInputs.digest &&
          !canIncrement(previous, binaryInputs, file => file.endsWith('.swift'))) {
        // Release products are separate from the indexed debug builds.
        await Promise.all(['arm64-apple-macosx/release', 'release', 'release.yaml'].map(name =>
          rm(join(scratch, name), { force: true, recursive: true })))
      }
      await ensureWorkspace()
      await rm(binaryStamp, { force: true })
      await writeJSON(binaryStamp + '.pending', binaryInputs)
      const status = await swiftBuild(host.args, env)
      if (status !== 0) return status
      await checkBuildInputs(host, hostContext, binaryInputs)
      await copyFile(join(scratch, 'release/effect-lint'), lint + '.tmp')
      await rename(lint + '.tmp', lint)
      await writeJSON(binaryStamp, { binary: hashFile(lint), inputs: binaryInputs })
      await rm(binaryStamp + '.pending', { force: true })
    }
    timing('host (source)')
    return 0
  }

  async function ensureWorkspace() {
    await mkdir(join(workspace, 'xcshareddata/swiftpm'), { recursive: true })
    await writeIfChanged(join(workspace, 'contents.xcworkspacedata'), Buffer.from(workspaceData))
    await writeIfChanged(join(workspace, 'xcshareddata/swiftpm/Package.resolved'), readFileSync(workspaceLock))
  }

  function makeLane({ extra = [], modules, name, summary, unit }) {
    const receipt = join(state, 'lanes', `${name}.receipt.json`)
    return {
      lintArgs: [
        '--swift', toolchain.swift, '--config', config, '--index-store', unit.index, '--receipt', receipt,
        ...[pkg, ...extra].flatMap(path => ['--source-root', path]),
        ...modules.flatMap(module => ['--module', module]),
      ],
      name,
      receipt,
      summary: join(pkg, summary),
      unit,
    }
  }

  function makeUnit({
    args,
    lock = workspaceLock,
    name,
    packages = [pkg, joy, editor, messages],
    scratchPath = scratch,
    selected,
    targets,
    triple,
  }) {
    // Selected files are those whose index units the lanes read: an edit to
    // anything else (a macro, a dependency) needs a full rebuild.
    const roots = [...core, 'EffectSwiftTCA', 'EffectSwiftTCATests', 'EffectSwiftTests']
      .flatMap(module => ['Sources', 'Tests'].map(group => join(pkg, group, module)))
    roots.push(join(joy, 'Sources/Joy'), join(joy, 'Tests/JoyTests'))
    roots.push(join(messages, 'Sources/FlickMessagesFeature'), join(messages, 'Tests/FlickMessagesFeatureTests'))
    return {
      args,
      index: join(scratchPath, triple, 'debug/index/store'),
      lock,
      name,
      packages,
      scratchPath,
      selected: selected ?? (file => workspaceSources.includes(file) || roots.some(root => file.startsWith(root + '/'))),
      stamp: join(state, 'lanes', `${name}.build.json`),
      targets,
    }
  }
}

// A clean checkout of the linter sources runs the analyzer CI published under
// the hash of their trees. Local edits, an unpublished hash, or a failed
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
  const url = `${artifacts}/${key}/effect-lint.zip`
  const download = await mkdtemp(join(state, 'download-'))
  try {
    // HEAD reaches R2 directly; the CDN caches a GET 404 for four hours.
    if (!(await fetch(url, { method: 'HEAD', signal: AbortSignal.timeout(30_000) })).ok) return
    const response = await fetch(url, { signal: AbortSignal.timeout(30_000) })
    if (!response.ok) return
    await writeFile(join(download, 'effect-lint.zip'), Buffer.from(await response.arrayBuffer()))
    const unpacked = join(download, 'unpacked')
    if (await launch(['/usr/bin/ditto', '-x', '-k', join(download, 'effect-lint.zip'), unpacked], env)) return
    if (!isExecutableFile(join(unpacked, 'effect-lint'))) return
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

async function buildInputs(unit, context) {
  const packagePaths = new Set()
  const roots = new Set()
  const visited = new Set()
  const lock = unit.lock ?? workspaceLock
  const packages = unit.packages ?? [pkg, joy, editor, messages]
  const metadataFiles = new Set([lock])
  // Every build resolves the packages in its workspace or root package.
  for (const path of packages) await visitPackage(path)
  for (const [path, name] of unit.targets ?? []) await visitTarget(path, name)
  for (const path of packagePaths) {
    for (const file of manifestFiles(path)) metadataFiles.add(file)
    metadataFiles.add(join(path, 'Package.resolved'))
    collectFiles(join(path, '.swiftpm/configuration'), metadataFiles)
  }
  context = digest({ args: unit.args, context, metadata: [...metadataFiles].sort().map(file => [file, optionalHash(file)]),
    workspace: packages.includes(pkg) ? workspaceData : null })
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
      ['node', launcher, 'package', '--package-path', path, '--scratch-path', directory, 'dump-package'], buildEnv,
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

function canIncrement(previous, current, selected) {
  if (!previous || previous.context !== current.context || previous.files.length !== current.files.length) return false
  // Unchanged bytes keep their products valid whatever their timestamp; only
  // edits to selected files may rely on SwiftPM's timestamp-driven rebuild.
  return current.files.every(([path, hash, time], index) => {
    const [oldPath, oldHash, oldTime] = previous.files[index]
    return path === oldPath && (hash === oldHash || (selected(path) && time > oldTime))
  })
}

async function checkBuildInputs(unit, context, expected) {
  if ((await buildInputs(unit, context)).digest !== expected.digest) {
    throw new Error(`inputs changed during the ${unit.name ?? 'host'} build; run the linter again`)
  }
}

async function resetBuild(directory) {
  if (!existsSync(directory)) return
  if (realpathSync(directory) !== directory) throw new Error(`refusing to reset a symlinked build directory: ${directory}`)
  // Drop SwiftDriver's incremental state and llbuild's inputs together; a
  // dependency edit with a preserved timestamp cannot reuse prior objects.
  // Checkouts and resolution state survive.
  await Promise.all(readdirSync(directory)
    .filter(name => /^(?:arm64|x86_64)-apple-|^build\.db(?:-|$)|^\.?buildSystem_|^(?:debug|release)(?:\.yaml)?$|^plugin-tools\.yaml$/.test(name))
    .map(name => rm(join(directory, name), { force: true, recursive: true })))
}

function swiftBuild(args, environment, scratchPath = scratch) {
  return launch(['node', launcher, 'build', '--scratch-path', scratchPath, ...args], environment)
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

async function writeIfChanged(path, bytes) {
  if (!existsSync(path) || !readFileSync(path).equals(bytes)) await writeFile(path, bytes)
}

function parseOptions(argv) {
  let values
  const args = argv[0] === '--' ? argv.slice(1) : argv
  try {
    ({ values } = parseArgs({
      allowPositionals: false,
      args,
      options: {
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
    buildFromSource: values['build-from-source'],
    selectedLanes: lanes,
    stats: values['runner-stats'],
    update: values['update-summaries'],
  }
}

function timing(phase) {
  if (stats) console.error(`effect-lint: ${phase} ${(performance.now() - started).toFixed(1)} ms elapsed`)
}
