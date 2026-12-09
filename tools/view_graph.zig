//! zig run tools/view_graph.zig < pipeline.dot > pipeline.html
const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var dot = try std.process.spawn(io, .{
        .argv = &.{ "dot", "-Tsvg" },
        .stdin = .inherit,
        .stdout = .pipe,
        .stderr = .inherit,
    });
    defer dot.kill(io);

    var read_buffer: [4096]u8 = undefined;
    var reader = dot.stdout.?.readerStreaming(io, &read_buffer);
    const svg = try reader.interface.allocRemaining(init.arena.allocator(), .unlimited);
    switch (try dot.wait(io)) {
        .exited => |code| if (code != 0) return error.GraphvizFailed,
        else => return error.GraphvizFailed,
    }

    // Inline the SVG element, skipping the standalone document's XML prolog.
    const start = std.mem.indexOf(u8, svg, "<svg") orelse return error.MissingSvg;
    var write_buffer: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(io, &write_buffer);
    try out.interface.writeAll(header ++ "\n");
    try out.interface.writeAll(svg[start..]);
    try out.interface.writeAll("\n" ++ footer ++ "\n");
    try out.interface.flush();
}

const header =
    \\<!doctype html><html lang="en"><meta charset="utf-8">
    \\<meta name="viewport" content="width=device-width, initial-scale=1">
    \\<title>zrx pipeline</title>
    \\<style>
    \\body{font:16px system-ui;margin:2rem;color:#192e35} h1{font-size:1.6rem}
    \\figure{overflow:auto;margin:1.5rem 0;padding:1rem 0}
    \\.node{cursor:pointer}.muted{opacity:.15}.selected path,.selected polygon{stroke:#235a89;stroke-width:3}
    \\.node:focus{outline:2px solid #235a89} button{padding:.45rem .8rem}
    \\</style><h1>Declared item paths</h1>
    \\<p>Select a stage to highlight its inputs and continuations. Use Tab and Enter to select with the keyboard.</p>
    \\<button id="reset" type="button">Show all paths</button>
    \\<output aria-live="polite"></output><figure>
;

const footer =
    \\</figure><script>
    \\const nodes = [...document.querySelectorAll('g.node')];
    \\const edges = [...document.querySelectorAll('g.edge')].map(el => {
    \\  const [from, to] = el.querySelector('title').textContent.split('->');
    \\  return {el, from, to};
    \\});
    \\function reachable(start, forward) {
    \\  const seen = new Set([start]), todo = [start];
    \\  while (todo.length) {
    \\    const id = todo.pop();
    \\    for (const {from, to} of edges) {
    \\      const next = forward ? to : from;
    \\      if ((forward ? from : to) === id && !seen.has(next)) { seen.add(next); todo.push(next); }
    \\    }
    \\  }
    \\  return seen;
    \\}
    \\function label(node) {
    \\  return [...node.querySelectorAll('text')].map(el => el.textContent).join(' — ');
    \\}
    \\function select(node) {
    \\  const id = node?.querySelector('title').textContent;
    \\  const before = reachable(id, false), after = reachable(id, true);
    \\  for (const other of nodes) {
    \\    const key = other.querySelector('title').textContent;
    \\    other.classList.toggle('muted', !!node && !before.has(key) && !after.has(key));
    \\    other.classList.toggle('selected', node === other);
    \\    other.setAttribute('aria-pressed', String(node === other));
    \\  }
    \\  for (const {el, from, to} of edges) {
    \\    el.classList.toggle('muted', !!node && !(before.has(from) && before.has(to)) && !(after.has(from) && after.has(to)));
    \\  }
    \\  document.querySelector('output').textContent = node ? label(node) : '';
    \\}
    \\for (const node of nodes) {
    \\  node.setAttribute('role', 'button'); node.setAttribute('tabindex', '0');
    \\  node.setAttribute('aria-label', label(node));
    \\  node.onclick = () => select(node);
    \\  node.onkeydown = e => { if (['Enter', ' '].includes(e.key)) {e.preventDefault(); select(node);} };
    \\}
    \\document.getElementById('reset').onclick = () => select(null);
    \\select(null);
    \\</script></html>
;
