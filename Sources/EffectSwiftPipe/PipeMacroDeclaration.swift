@attached(member, names: arbitrary)
@attached(memberAttribute)
@attached(extension, conformances: PipeRoot, DefaultPipe)
public macro Pipe() = #externalMacro(module: "EffectSwiftMacros", type: "PipeMacro")
