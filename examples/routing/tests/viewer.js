// Browser assertions for the HTML emitted by tools/view_graph.zig.
(() => {
  const result = document.createElement('output');
  result.id = 'viewer-test';
  document.body.append(result);
  try {
    const nodes = [...document.querySelectorAll('g.node[role="button"]')];
    function stage(detail) {
      const matches = nodes.filter(node =>
        [...node.querySelectorAll('text')].some(text => text.textContent.trim() === detail));
      if (matches.length !== 1) throw new Error("Expected one stage labeled " + detail);
      return matches[0];
    }
    const refund = stage('kind == .refund');
    const amount = stage('-cents');
    const sum = stage('sum');
    const other = stage('cents - 250');
    refund.dispatchEvent(new MouseEvent('click', { bubbles: true }));
    const opacity = node => Number(getComputedStyle(node).opacity);
    if (refund.getAttribute('aria-pressed') !== 'true' ||
        opacity(amount) !== 1 || opacity(sum) !== 1 || opacity(other) >= 1)
      throw new Error("Selecting a refund should highlight its amount and the shared sum and dim the other map");
    document.getElementById('reset').click();
    if (refund.getAttribute('aria-pressed') !== 'false' || opacity(other) !== 1)
      throw new Error("Reset should restore all paths");
    result.textContent = 'passed';
  } catch (err) {
    result.textContent = err.message;
  }
})();
