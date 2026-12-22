import { readFile } from "node:fs/promises";
import { join } from "node:path";
import {
  type Block,
  codeSpan,
  contextBlock,
  ended,
  type Env,
  escapeMrkdwn,
  fitLines,
  header,
  InputError,
  type Io,
  jobResult,
  optionalCount,
  processIo,
  required,
  runContext,
  runStep,
  section,
  type SlackPayload,
} from "#ci/slack.ts";

export const SECRET_NAME = "PERMITIO_SECURITY_ALERTS_SLACK_WEBHOOK_URL";
const SEVERITIES = ["CRITICAL", "HIGH", "MEDIUM", "LOW", "UNKNOWN"] as const;
type Severity = (typeof SEVERITIES)[number];

export interface ImageVulnerability {
  readonly id: string;
  readonly package: string;
  readonly installed: string;
  /** The versions that fix it, as Trivy gives them; null when there is no fix yet. */
  readonly fixed: string | null;
  readonly severity: Severity;
  /** Where Trivy found the package: the image's OS, or a lockfile in it. */
  readonly target: string;
}

export type ImageReport =
  | { readonly state: "missing" }
  | { readonly state: "unreadable"; readonly reason: string }
  | {
      readonly state: "read";
      readonly image: string;
      readonly vulnerabilities: readonly ImageVulnerability[];
    };

type Json = Readonly<Record<string, unknown>>;

function object(value: unknown, what: string): Json {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new InputError(`${what} is not a JSON object.`);
  }
  return value as Json;
}

function list(value: Json, key: string, what: string): readonly unknown[] {
  const item = value[key];
  if (!Array.isArray(item)) {
    throw new InputError(`${what} has no list ${key}.`);
  }
  return item;
}

function string(value: Json, key: string, what: string): string {
  const item = value[key];
  if (typeof item !== "string") {
    throw new InputError(`${what} has no text ${key}.`);
  }
  return item;
}

function severity(value: Json, key: string, what: string): Severity {
  const item = value[key];
  const found = SEVERITIES.find((known) => known === item);
  if (found === undefined) {
    throw new InputError(`${what} has no severity ${key}.`);
  }
  return found;
}

function isMissing(error: unknown): boolean {
  return typeof error === "object" && error !== null && "code" in error && error.code === "ENOENT";
}

function optionalList(value: Json, key: string, what: string): readonly unknown[] {
  return value[key] === undefined || value[key] === null ? [] : list(value, key, what);
}

function parseImageVulnerability(value: unknown, target: string, what: string): ImageVulnerability {
  const item = object(value, what);
  const fixed = item["FixedVersion"];
  if (fixed !== undefined && typeof fixed !== "string") {
    throw new InputError(`${what} has a FixedVersion that is not text.`);
  }
  return {
    id: string(item, "VulnerabilityID", what),
    package: string(item, "PkgName", what),
    installed: string(item, "InstalledVersion", what),
    fixed: fixed === undefined || fixed === "" ? null : fixed,
    severity: severity(item, "Severity", what),
    target,
  };
}

/** The report `trivy image --format json` writes; an InputError says what does not fit. */
export function parseImageReport(value: unknown): ImageReport {
  const what = "The Trivy image report";
  const report = object(value, what);
  const results = list(report, "Results", what);
  if (!results.length) throw new InputError("Empty Trivy results");
  return {
    state: "read",
    image: string(report, "ArtifactName", what),
    vulnerabilities: results.flatMap((entry, index) => {
      const where = `Results[${index}]`;
      const result = object(entry, where);
      const target = string(result, "Target", where);
      return optionalList(result, "Vulnerabilities", where).map((item, at) =>
        parseImageVulnerability(item, target, `${where}.Vulnerabilities[${at}]`),
      );
    }),
  };
}

/** The Trivy report at `path`: missing when the scan wrote none. */
export async function readImageReport(path: string): Promise<ImageReport> {
  let raw: string;
  try {
    raw = await readFile(path, "utf8");
  } catch (error) {
    if (isMissing(error)) {
      return { state: "missing" };
    }
    throw error;
  }
  try {
    return parseImageReport(JSON.parse(raw));
  } catch (error) {
    if (error instanceof SyntaxError) {
      return { state: "unreadable", reason: "it is not JSON" };
    }
    if (error instanceof InputError) {
      return { state: "unreadable", reason: error.message };
    }
    throw error;
  }
}

// ---------------------------------------------------------------------------
// What the run found

const isSevere = (value: Severity) => value === "CRITICAL" || value === "HIGH";
const bySeverity = (a: ImageVulnerability, b: ImageVulnerability) =>
  SEVERITIES.indexOf(a.severity) - SEVERITIES.indexOf(b.severity);

function imageLine(item: ImageVulnerability): string {
  const fix = item.fixed === null ? "no fix available" : `fixed in ${codeSpan(item.fixed)}`;
  return (
    `• ${codeSpan(item.package)} ${codeSpan(item.installed)} — ` +
    `${escapeMrkdwn(item.id)} (${item.severity}) — ${fix} — ${escapeMrkdwn(item.target)}`
  );
}

function pipReview(env: Env, findings: ImageVulnerability[], now: number) {
  const expires = env["PIP_EXPIRES"];
  if (!expires) return null;
  const days = Math.ceil((Date.parse(expires + "T00:00:00Z") - now) / 86_400_000);
  const both = env["PIP_ACCEPTED"] === "opal-client,opal-server";
  const active = days > 0 && both;
  const onlyReviewed =
    active &&
    findings.length === 2 &&
    findings.every(
      (item) =>
        item.id === "CVE-2025-47273" &&
        item.package === "setuptools" &&
        item.installed === "70.3.0" &&
        item.severity === "HIGH",
    );
  const state =
    !Number.isFinite(days) || days <= 0
      ? "Expired"
      : !both
        ? "Stale match"
        : days <= 30
          ? "Expires soon"
          : "Active";
  const warning = active && days > 30 ? "" : ":warning: ";
  const text =
    `${warning}*PER-22014 · ${state}* · pip SBOM false positives for CVE-2025-47273\n` +
    `Matched images: ${escapeMrkdwn(env["PIP_ACCEPTED"] || "none")}. ` +
    `Cutoff: ${escapeMrkdwn(expires)} at 00:00 UTC.`;
  return { text, onlyReviewed };
}

/** Report only counts and advisory metadata. Secret values never enter the notifier. */
export function buildWeeklyMessage(
  env: Env,
  reports: ImageReport[],
  now = Date.now(),
): SlackPayload | null {
  const context = runContext(env);
  const scan = jobResult(env, "SCAN_RESULT");
  const download = jobResult(env, "DOWNLOAD_RESULT");
  const history = jobResult(env, "HISTORY_RESULT");
  const leaks = optionalCount(env, "GITLEAKS_COUNT");
  const verified = optionalCount(env, "VERIFIED_COUNT");
  const open = optionalCount(env, "QUEUE_COUNT");
  const age = optionalCount(env, "OLDEST_DAYS");
  const read = reports.filter((report) => report.state === "read");
  const missing = reports.filter((report) => report.state !== "read");
  const findings = read.flatMap((report) => report.vulnerabilities).sort(bySeverity);
  const incomplete =
    scan !== "success" ||
    download !== "success" ||
    read.length !== 4 ||
    history !== "success" ||
    leaks === null ||
    verified === null ||
    open === null ||
    (open > 0 && age === null);
  const review = pipReview(env, findings, now);
  if (!review && !incomplete && !findings.length && !leaks && !verified) return null;
  const alert =
    incomplete ||
    verified ||
    (review ? !review.onlyReviewed : findings.some((item) => isSevere(item.severity)));
  const title = alert ? ":rotating_light: Security alert" : ":information_source: Security notice";
  const failed = !read.length && leaks === null && verified === null;
  const summary = failed ? "Weekly scan failed" : "Weekly security scan";
  const text = `${title} · ${summary} · ${escapeMrkdwn(context.repo)} (${escapeMrkdwn(context.branch)})`;
  const errors: string[] = [];
  if (scan !== "success") errors.push(`Image scan ${ended(scan)}`);
  if (download !== "success") errors.push(`Download ${ended(download)}`);
  if (missing.length) errors.push(`Reports ${missing.map((item) => item.state).join(", ")}`);
  if (reports.length !== 4) errors.push("Expected four image reports");
  const historyField = (count: number | null) => {
    const status = history === "success" ? "" : `:x: History scan ${ended(history)}. `;
    return status + (count === null ? ":x: No result" : `${count} findings`);
  };
  const fields = [
    `*Trivy · fixable high and critical*\n${errors.length ? ":x: " + errors.join(". ") : "Four images scanned"}. ${findings.length} findings in available reports.`,
    `*Gitleaks · history*\n${historyField(leaks)}`,
    `*TruffleHog · verified*\n${historyField(verified)}`,
    `*Dependabot*\n${
      open === null || (open && age === null)
        ? ":x: Queue unavailable"
        : open
          ? `${age! > 7 ? ":warning: " : ""}${open} open, oldest ${age} days`
          : "None open"
    }`,
  ];
  const blocks: Block[] = [
    alert ? header(`${title} · ${summary} · ${context.repo}`) : section(text),
    { type: "section", fields: fields.map((value) => ({ type: "mrkdwn", text: value })) },
  ];
  if (review) blocks.push(section(review.text));
  if (failed) blocks.push(section("Trivy, Gitleaks and TruffleHog returned no usable results."));
  if (findings.length)
    blocks.push(section(`*Image advisories*\n${fitLines(findings.map(imageLine), 10)}`));
  blocks.push(contextBlock(context));
  return { text, blocks, unfurl_links: false, unfurl_media: false };
}

export async function main(io: Io): Promise<number> {
  return runStep(io, async () => {
    const directory = required(io.env, "REPORT_DIR");
    const reports = await Promise.all(
      [1, 2, 3, 4].map((i) => readImageReport(join(directory, `image-${i}.json`))),
    );
    const payload = buildWeeklyMessage(io.env, reports);
    if (!payload) return { nothing: "Weekly scans passed with no findings." };
    return {
      payload,
      secretName: SECRET_NAME,
      what: "the weekly security report",
      notConfigured: `Set ${SECRET_NAME} to receive security alerts.`,
    };
  });
}

if (import.meta.main) process.exitCode = await main(processIo());
