// Every number on the site comes from benchmarks.json, which `rake bench` rewrites before each release.
const METRICS = [
  { key: "renders_per_second", title: "Renders per second", better: "higher" },
  { key: "compiles_per_second", title: "Compiles per second", better: "higher" },
  { key: "render_allocations", title: "Objects allocated per render", better: "lower" },
  { key: "compile_allocations", title: "Objects allocated per compile", better: "lower" }
];

const element = (tag, attributes = {}, ...children) => {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (name === "style") Object.entries(value).forEach(([property, setting]) => node.style.setProperty(property, setting));
    else node.setAttribute(name, value);
  }
  node.append(...children);
  return node;
};
const formatNumber = (value) => value.toLocaleString("en");
const formatRatio = (ratio) => `${Number(ratio.toFixed(ratio < 10 ? 1 : 0))}×`;
// Under 1 ms, three significant digits, as the bench keeps them.
const formatSeconds = (milliseconds) => milliseconds < 1 ? `${milliseconds.toLocaleString("en", { maximumSignificantDigits: 3 })} ms`
  : milliseconds < 1000 ? `${formatNumber(milliseconds)} ms` : `${(milliseconds / 1000).toFixed(1)} s`;
const named = (list, name) => list.find((entry) => entry.name === name);
const fill = (selector, text) => document.querySelectorAll(selector).forEach((node) => { node.textContent = text; });

function columnChart({ title, better, rows, format = formatNumber }) {
  const maximum = Math.max(...rows.map((row) => row.value));
  const columns = element("div", { class: "columns", style: { "--count": rows.length }, role: "img", "aria-label": `${title}: ${rows.map((row) => `${row.name} ${format(row.value)}`).join(", ")}` });
  for (const row of rows) {
    const superSlim = row.name.startsWith("SuperSlim") || row.name.startsWith("super-slim") ? " super_slim" : "";
    columns.append(element("div", { class: `column${superSlim}`, title: `${row.label || row.name}: ${format(row.value)}` },
      element("span", { class: "column-value" }, format(row.value)),
      element("div", { class: `column-bar${superSlim}`, style: { height: `${(row.value / maximum) * 100}%` } }),
      element("span", { class: "column-name" }, row.name)));
  }
  const table = element("table", {},
    element("thead", {}, element("tr", {}, element("th", { scope: "col" }, "Engine"), element("th", { scope: "col", class: "number" }, title))),
    element("tbody", {}, ...rows.map((row) => element("tr", {},
      element("td", {}, row.label || row.name),
      element("td", { class: "number" }, format(row.value))))));
  return element("figure", { class: "chart" },
    element("h3", {}, `${title} `, element("small", {}, `(${better} is better)`)),
    columns,
    element("details", {}, element("summary", {}, "Table"), table));
}

function speedups(benchmarks) {
  const compile = benchmarks.corpora.map((corpus) => named(corpus.engines, "Slim").milliseconds / named(corpus.engines, "SuperSlim").milliseconds);
  const superSlim = named(benchmarks.engines, "SuperSlim");
  const slim = named(benchmarks.engines, "Slim");
  const slimLint = benchmarks.tools?.commands.find((command) => command.name.startsWith("slim-lint"));
  return {
    // The smaller of the corpora ratios: the headline never picks the flattering one.
    // Whole apps only: one page compiles about twice the speedup of a real app, so without a corpus there is no headline.
    compile: compile.length ? Math.min(...compile) : null,
    render: superSlim.renders_per_second / slim.renders_per_second,
    renderAllocations: slim.render_allocations / superSlim.render_allocations,
    // CPU time, not wall time: super-slim spreads over every core, slim-lint uses one, so wall time depends on the machine.
    lint: slimLint && slimLint.cpu_milliseconds / named(benchmarks.tools.commands, "super-slim lint").cpu_milliseconds
  };
}

function measuredOn(benchmarks) {
  const ruby = benchmarks.ruby.split(" (")[0].replace("ruby", "Ruby");
  return `Measured ${benchmarks.measured_on} on ${ruby}${benchmarks.yjit ? " with YJIT" : ""}.`;
}

function renderHome(benchmarks) {
  const ratio = speedups(benchmarks);
  fill("[data-sha='Slim']", benchmarks.html_sha256.Slim);
  fill("[data-sha='SuperSlim']", benchmarks.html_sha256["SuperSlim"]);
  fill("[data-version='Slim']", `Slim ${named(benchmarks.engines, "Slim").version}`);

  const tiles = document.getElementById("tiles");
  if (!tiles) return;
  // The corpus behind the headline ratio, so its detail matches the number above it.
  const compileRatio = (corpus) => named(corpus.engines, "Slim").milliseconds / named(corpus.engines, "SuperSlim").milliseconds;
  const slowest = benchmarks.corpora.reduce((slowest, corpus) => !slowest || compileRatio(corpus) < compileRatio(slowest) ? corpus : slowest, null);
  const tile = (value, label, detail) => element("div", { class: "tile" },
    element("span", { class: "tile-value" }, value), element("span", { class: "tile-label" }, label), element("span", { class: "tile-detail" }, detail));
  // Without a corpus (rake bench run without one), there is no compile tile: one page would double the real speedup.
  // Built first and appended at once, so a tile that throws leaves none above the error note.
  const built = [];
  if (slowest) {
    built.push(tile(formatRatio(ratio.compile), "faster compilation",
      `${formatNumber(slowest.templates)} templates of ${slowest.label.replace(/^A /, "a ")}: ${formatSeconds(named(slowest.engines, "SuperSlim").milliseconds)} instead of ${formatSeconds(named(slowest.engines, "Slim").milliseconds)}`));
  }
  built.push(
    tile(formatRatio(ratio.render), "faster rendering", `${formatNumber(named(benchmarks.engines, "SuperSlim").renders_per_second)} pages a second; plain ERB with Erubi: ${formatNumber(named(benchmarks.engines, "Erubi").renders_per_second)}`),
    tile(formatRatio(ratio.renderAllocations), "fewer allocations per render", `${named(benchmarks.engines, "SuperSlim").render_allocations} objects instead of ${named(benchmarks.engines, "Slim").render_allocations}`));
  if (ratio.lint) {
    const slimLint = benchmarks.tools.commands.find((command) => command.name.startsWith("slim-lint"));
    // A percentage, "1.1×" would hide a gap this small; and "more" when super-slim takes more, as it could on more cores.
    const saved = Math.round((1 - 1 / ratio.lint) * 100);
    built.push(tile(`${Math.abs(saved)}%`, saved >= 0 ? "less CPU than slim-lint" : "more CPU than slim-lint",
      `${formatNumber(benchmarks.tools.templates)} templates: ${formatSeconds(named(benchmarks.tools.commands, "super-slim lint").cpu_milliseconds)} of CPU over ${benchmarks.tools.processors} cores, ${formatSeconds(slimLint.cpu_milliseconds)} for slim-lint on one`));
  }
  const corpusCount = benchmarks.corpora.length;
  // rake bench writes at most two: the app given in SUPER_SLIM_CORPUS and the open-source one.
  const compileSource = corpusCount > 1 ? " Compilation is the corpus of the benchmarks page where SuperSlim gains least."
    : corpusCount === 1 ? " Compilation is the corpus on the benchmarks page." : "";
  const note = `${measuredOn(benchmarks)}${compileSource}`;
  tiles.append(...built);
  fill("#tiles-note", note);
}

function hideSection(id, hidden) {
  document.getElementById(id).hidden = hidden;
  document.querySelector(`a[href="#${id}"]`).closest("li").hidden = hidden;
}

// Each section of the benchmarks page renders on its own and appends at once, so one that throws leaves the others
// and says so in its own note.
function renderPage(benchmarks) {
  const charts = METRICS.map((metric) => columnChart({ ...metric, rows: benchmarks.engines.map((engine) => ({ name: engine.name, label: `${engine.name} ${engine.version}`, value: engine[metric.key] })) }));
  const note = `The same page — ${benchmarks.page} — written in Slim, Haml and ERB, compiled and rendered by each engine, which all produce the same HTML. ${measuredOn(benchmarks)}`;
  document.getElementById("charts").append(...charts);
  fill("#bench-note", note);
}

function renderCorpora(benchmarks) {
  const versionByName = Object.fromEntries(benchmarks.engines.map((engine) => [engine.name, engine.version]));
  const corpora = benchmarks.corpora.map((corpus) => {
    const rowsFor = (key) => corpus.engines.map((engine) => ({ name: engine.name, label: `${engine.name} ${versionByName[engine.name]}`, value: engine[key] }));
    return element("div", { class: "corpus" },
      element("h3", {}, `${corpus.label}: ${formatNumber(corpus.templates)} templates`),
      element("div", { class: "charts" },
        columnChart({ title: "Time to compile them all", better: "lower", rows: rowsFor("milliseconds"), format: formatSeconds }),
        columnChart({ title: "Objects allocated", better: "lower", rows: rowsFor("allocations") })));
  });
  document.getElementById("corpora").append(...corpora);
}

function renderTools(benchmarks) {
  const tools = benchmarks.tools;
  if (!tools) return;
  const rowsFor = (key) => tools.commands.map((command) => ({ name: command.name.replace(/ \d[\d.]*$/, ""), label: command.name, value: command[key] }));
  document.getElementById("tools").append(
    element("h3", {}, `${formatNumber(tools.templates)} templates of the open-source corpus`),
    element("div", { class: "charts" },
      columnChart({ title: "Wall time", better: "lower", rows: rowsFor("milliseconds"), format: formatSeconds }),
      columnChart({ title: "CPU time, all processes", better: "lower", rows: rowsFor("cpu_milliseconds"), format: formatSeconds })));
  // SKIP_SLIM_LINT=1 leaves slim-lint out of the run, and then out of the note.
  const withSlimLint = tools.commands.some((command) => command.name.startsWith("slim-lint"));
  fill("#tools-note", withSlimLint
    ? `super-slim splits the templates between ${tools.processors} processes, one per core; slim-lint uses one. CPU time adds up every process, so it compares the work itself. slim-lint runs with YJIT, as super-slim does, and without its RuboCop linter, which SuperSlim has no equivalent of. Wall time is the median of 3 runs, CPU time their mean.`
    : `super-slim splits the templates between ${tools.processors} processes, one per core. CPU time adds up every process. slim-lint was left out of this run. Wall time is the median of 3 runs, CPU time their mean.`);
}

// A failed download and a rendering bug say different things, and both reach the console.
function attempt(render, note, benchmarks) {
  try {
    render(benchmarks);
  } catch (error) {
    console.error(error);
    fill(note, "The benchmark numbers could not be shown: see docs/benchmarks.json in the repository.");
  }
}

const benchmarksPage = Boolean(document.getElementById("charts"));
fetch("benchmarks.json").then((response) => response.json()).then((benchmarks) => {
  attempt(renderHome, "#tiles-note", benchmarks);
  if (!benchmarksPage) return;
  // A section the run left out is hidden, with its entry in the contents.
  hideSection("apps", !benchmarks.corpora.length);
  hideSection("tooling", !benchmarks.tools);
  attempt(renderPage, "#bench-note", benchmarks);
  attempt(renderCorpora, "#apps-note", benchmarks);
  attempt(renderTools, "#tools-note", benchmarks);
}, (error) => {
  console.error(error);
  fill("#bench-note, #tiles-note", "The benchmark numbers could not be loaded: see docs/benchmarks.json in the repository.");
  if (benchmarksPage) ["apps", "tooling"].forEach((id) => hideSection(id, true));
}).catch((error) => {
  // Whatever throws outside attempt(), so the page never stays on "Loading the latest numbers…".
  console.error(error);
  fill("#bench-note, #tiles-note", "The benchmark numbers could not be shown: see docs/benchmarks.json in the repository.");
});
