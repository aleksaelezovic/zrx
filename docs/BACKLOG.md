# Backlog

The stream core is experimental. The previous API and extension catalog remain
in the history of `main`. They are outside the scope of this replacement.

## Decisions left open

- Application-wide shutdown requested by a pipeline. Today a caller can inject
  its own coordination primitive. A stream returning `.done` stops only its own
  producer.
- Consumers of declaration metadata, such as inspection and tracing. The core
  preserves metadata at compile time without interpreting it.
