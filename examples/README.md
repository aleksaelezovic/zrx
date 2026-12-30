# Examples

Run all three with `zig build example`. The build checks their exact output.

| Command | What to look for |
| --- | --- |
| [`zig build example-quickstart`](quickstart/main.zig) | One array enters a pipeline. A fold emits once at the end. |
| [`zig build example-errors`](errors/main.zig) | A full buffer emits an error. A tap reports it and the pipeline stops. |
| [`zig build example-scopes`](scopes/main.zig) | Two concurrent streams share a database. The worker gets its own configuration and queue. |
