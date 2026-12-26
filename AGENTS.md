# Pipe design rules

- **Keep pipes opaque.** Use a pipe's contract. Never inspect a child instance's
  fields or infer its implementation from its layout.
- **Keep one lifecycle.** Every pipe instance supports `init(scope, out)`,
  `push(item) Flow` and `deinit() void`. Flushing stays inside `deinit`.
- **Compose recursively.** A sequence is a pipe. It initializes its direct
  children and calls each child's `deinit()` once in stream order. Each child
  handles its own nested pipes.
- **Keep ownership local.** A caller-supplied output belongs to the caller.
  Leave it open when the pipe ends.
- **Let DI own resources.** DI handles acquisition, rollback and release.
  Acquire the scope before initializing its pipes and release it after their
  teardown.
- **Send processing errors as values.** Sources and operators push errors
  through the stream. A failure to acquire the initial scope returns to the
  caller before the stream starts.
- **Make complexity explicit.** Discuss new lifecycle phases, ownership flags,
  auxiliary types and contract changes with the user before introducing them.
  Explain the problem, alternatives and tradeoffs.
