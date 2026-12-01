// Generates Sources/VersaceCore/GradingGolden.swift: reference values computed by the ORIGINAL grading.js.
// The Swift port (Grading.swift) is checked against these in `--selftest`.
//
//   node Tools/gen-grading-golden.mjs <path/to/grading.js> [path/to/backup.json]
import { readFileSync, writeFileSync, copyFileSync, mkdtempSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const gradingPath = process.argv[2];
const backupPath = process.argv[3];
if (!gradingPath) {
  console.error("Usage: node Tools/gen-grading-golden.mjs <path/to/grading.js> [path/to/backup.json]");
  process.exit(1);
}

// grading.js is plain ESM; copy it next to a .mjs name so Node loads it regardless of package.json "type".
const tmp = mkdtempSync(join(tmpdir(), "versace-golden-"));
copyFileSync(gradingPath, join(tmp, "grading.mjs"));
const G = await import(pathToFileURL(join(tmp, "grading.mjs")).href);

const N = (v) => (v == null ? null : Number(v));
function normalize(sems) {
  const by = (k) => (a, b) => (a[k] ?? 0) - (b[k] ?? 0);
  return sems.map((s) => ({
    ...s,
    courses: (s.courses || []).sort(by("sort_order")).map((c) => ({
      ...c,
      components: (c.components || []).sort(by("sort_order")).map((p) => ({
        ...p, weight: Number(p.weight), best_n: N(p.best_n),
        assessments: (p.assessments || []).sort(by("seq")).map((a) => ({ ...a, score: N(a.score), max_score: N(a.max_score) })),
      })),
    })),
  }));
}

const XS = [0, 40, 70, 100, 130];
const TARGETS = [0, 40, 55, 60, 70, 75, 80, 85, 95, 100, 120];

function snapshot(course, wi) {
  const ev = G.evalCourse(course, wi);
  return {
    standing: ev.standing, secured: ev.secured, max: ev.max, avg: ev.avg, decided: ev.decided,
    remaining: ev.remaining, hiX: ev.hiX, totalW: ev.totalW,
    letter: ev.standing == null ? null : G.letterOf(ev.standing).l,
    finalAt: XS.map((x) => ev.finalAt(x)),
    comps: ev.comps.map(({ c, r }) => ({
      id: c.id, current: r.current, bank: r.bank, done: r.done, hyp: r.hyp, total: r.total, open: r.open, topPot: r.topPot,
      fill: XS.map((x) => r.fill(x)), fillInf: r.fill(Infinity),
    })),
    targets: TARGETS.map((T) => { const t = G.solveTarget(ev, T); return { T, kind: t.kind, x: t.x ?? null }; }),
  };
}

// What-if scenarios per course: every open assessment gets the same hypothetical value (a few values, plus junk input).
function scenarios(course) {
  const open = course.components.flatMap((p) => p.assessments).filter(G.isOpen);
  const mk = (v) => Object.fromEntries(open.map((a) => [a.id, v]));
  const out = [{ name: "none", wi: {} }];
  for (const v of ["0", "55", "85", "100", "140"]) out.push({ name: `all=${v}`, wi: mk(v) });
  out.push({ name: "junk", wi: { ...mk("abc"), [open[0]?.id ?? "x"]: "72.5" } });
  out.push({ name: "blank", wi: mk("") });
  return out;
}

// ---- synthetic edge cases (named, self-contained) ----
const A = (id, label, score, max, status = "graded", note = "") => ({ id, label, seq: 0, score, max_score: max, status, note });
const comp = (id, w, assessments, extra = {}) => ({
  id, name: id, weight: w, method: "avg", best_n: null, cap_at_100: true, sort_order: 0, count_estimated: false,
  assessments: assessments.map((a, i) => ({ ...a, seq: i + 1 })), ...extra,
});
const synthetic = [
  { id: "syn-bonus-capped", short_name: "S1", name: "S1", sks: 3, note: "", components: [
    comp("quiz", 0.4, [A("q1", "Q1", 120, 100), A("q2", "Q2", 60, 100), A("q3", "Q3", null, 100, "pending")]),
    comp("exam", 0.6, [A("e1", "E1", null, 100, "pending")]) ] },
  { id: "syn-bonus-uncapped", short_name: "S2", name: "S2", sks: 2, note: "", components: [
    comp("quiz", 0.5, [A("q1", "Q1", 150, 150), A("q2", "Q2", 40, 100), A("q3", "Q3", null, 150, "pending")], { cap_at_100: false }),
    comp("exam", 0.5, [A("e1", "E1", 80, 100)]) ] },
  { id: "syn-bestn", short_name: "S3", name: "S3", sks: 4, note: "", components: [
    comp("lab", 0.5, [A("l1", "L1", 90, 100), A("l2", "L2", 30, 100), A("l3", "L3", 70, 100), A("l4", "L4", null, 100, "pending")],
      { method: "best_n", best_n: 2 }),
    comp("final", 0.5, [A("f1", "F1", null, 100, "submitted")]) ] },
  { id: "syn-excused-null-max", short_name: "S4", name: "S4", sks: 1, note: "", components: [
    comp("hw", 0.5, [A("h1", "H1", 10, 20), A("h2", "H2", null, null, "pending"), A("h3", "H3", null, 100, "excused")]),
    comp("mid", 0.5, [A("m1", "M1", 0, 100), A("m2", "M2", null, 130, "pending")]) ] },
  { id: "syn-empty-and-zero-weight", short_name: "S5", name: "S5", sks: 1, note: "", components: [
    comp("none", 0.5, []), comp("zero", 0, [A("z1", "Z1", 50, 100)]), comp("last", 0.5, [A("x1", "X1", 100, 100)]) ] },
  { id: "syn-all-done", short_name: "S6", name: "S6", sks: 2, note: "", components: [
    comp("a", 0.5, [A("a1", "A1", 88, 100)]), comp("b", 0.5, [A("b1", "B1", 91, 100)]) ] },
  { id: "syn-null-cap-flag", short_name: "S7", name: "S7", sks: 2, note: "", components: [
    comp("a", 1, [A("a1", "A1", 130, 100), A("a2", "A2", null, 100, "pending")], { cap_at_100: null }) ] },
];

const cases = [];
for (const course of synthetic) for (const sc of scenarios(course)) cases.push({ name: `${course.id}/${sc.name}`, course, wi: sc.wi, expect: snapshot(course, sc.wi) });

// ---- optional backup fixture: expected values only ----
const realCases = [];
if (backupPath && existsSync(backupPath)) {
  const real = normalize(JSON.parse(readFileSync(backupPath, "utf8")));
  for (const s of real) for (const course of s.courses) for (const sc of scenarios(course))
    realCases.push({ name: `real:${course.id}/${sc.name}`, courseId: course.id, wi: sc.wi, expect: snapshot(course, sc.wi) });
}

const letters = [100, 85, 84.999, 80, 79.99, 75, 70, 65, 60, 55, 54.9, 40, 39.99, 0, -5].map((v) => ({ v, l: G.letterOf(v).l, w: G.letterOf(v).w }));

const payload = JSON.stringify({ cases, realCases, letters });
const swift = `// GENERATED by Tools/gen-grading-golden.mjs from the original grading.js — do not edit by hand.
// Reference values for verifying the Swift grading port in \`--selftest\`.
enum GradingGolden {
    static let json = #"""
${payload}
"""#
}
`;
const out = join(here, "..", "Sources", "VersaceCore", "GradingGolden.swift");
writeFileSync(out, swift);
console.log(`wrote ${out}: ${cases.length} synthetic + ${realCases.length} real-backup cases (${(payload.length / 1024).toFixed(0)} KB)`);
