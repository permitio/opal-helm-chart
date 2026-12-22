import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { test } from "node:test";
import { buildPreviews, MESSAGES } from "#ci/slack-previews.ts";
import { TRUNCATED, validatePayload } from "#ci/slack.ts";
import { parseImageReport, readImageReport, buildWeeklyMessage } from "#ci/security-slack.ts";
import { RUNNER_ENV } from "#ci/slack-testing.ts";

test("workflows and previews cover the same jobs and final fallback steps", async () => {
  const folder = join(import.meta.dirname, "..", "workflows");
  const seen: string[] = [];
  for (const file of await readdir(folder)) {
    if (!/\.ya?ml$/.test(file)) continue;
    const path = join(folder, file);
    const source = await readFile(path, "utf8");
    assert.doesNotMatch(source, /pull_request_target/);
    const jobs = JSON.parse(
      execFileSync("yq", ["-o=json", ".jobs", path], { encoding: "utf8" }),
    ) as Record<string, { if?: string; steps?: { run?: string; name?: string; if?: string }[] }>;
    for (const [job, config] of Object.entries(jobs)) {
      const steps = config.steps ?? [];
      const posts = steps.filter((s) => s.run?.includes("-slack.ts"));
      if (!posts.length && !steps.some((s) => s.name === "Post that the run failed")) continue;
      assert.equal(posts.length, 1);
      assert.match(config.if ?? "", /always\(\).*permitio\/opal-helm-chart/);
      assert.ok(steps.every((s) => s.if?.includes("always()")));
      assert.equal(steps.at(-1)?.name, "Post that the run failed");
      assert.match(steps.at(-1)?.if ?? "", /steps.post.outcome != 'success'/);
      seen.push(`${file}#${job} ${posts[0]?.run}`);
    }
  }
  assert.deepEqual(
    seen.sort(),
    MESSAGES.map((m) => `${m.workflow}#${m.job} node .github/scripts/${m.name}-slack.ts`).sort(),
  );
});

test("messages are readable, bounded, inert, and distinguish an incomplete scan from a clean run", async () => {
  const cases = await buildPreviews();
  assert.equal(cases.get("security--success"), null);
  for (const [name, payload] of cases) {
    if (name === "security--success") continue;
    assert.ok(payload, name);
    assert.deepEqual(validatePayload(payload), payload);
    const json = JSON.stringify(payload);
    assert.ok(!json.includes(TRUNCATED));
    assert.match(json, /actions\/runs\/42/);
    if (name.endsWith("worst-case")) {
      assert.match(json, /&lt;!channel&gt;/);
      assert.doesNotMatch(json, /@here|<!channel>/);
    }
  }
  for (const msg of MESSAGES) {
    assert.ok(cases.get(msg.name + "--worst-case"));
    assert.match(cases.get(msg.name + "--fallback")?.text ?? "", /failed/i);
    assert.match(JSON.stringify(cases.get(msg.name + "--cancelled")), /cancelled/);
  }
  assert.match(cases.get("security--failure")?.text ?? "", /scan failed/);
  assert.match(cases.get("security--missing")?.text ?? "", /Security alert/);
  assert.match(cases.get("security--notice")?.text ?? "", /Security notice/);
  assert.match(cases.get("security--verified")?.text ?? "", /Security alert/);
  assert.match(JSON.stringify(cases.get("security--mixed")), /CVE-TEST-22/);
  const release = JSON.stringify(cases.get("release--success"));
  assert.match(release, /releases\/tag\/1\.2\.3/);
  assert.match(release, /blob\/1\.2\.3\/README\.md#install-a-published-version/);
  assert.doesNotMatch(release, /helm upgrade/);
  assert.match(cases.get("release--failure")?.text ?? "", /incomplete/);
});

test("invalid reports and absent counts cannot produce a quiet run", async () => {
  for (const bad of [
    { error: "offline" },
    { ArtifactName: "x", Results: [] },
    { ArtifactName: "x", Results: [{ Target: "x", Vulnerabilities: [{}] }] },
  ]) {
    assert.throws(() => parseImageReport(bad));
  }
  assert.equal((await readImageReport(import.meta.filename)).state, "unreadable");
  const clean = parseImageReport({ ArtifactName: "x", Results: [{ Target: "alpine" }] });
  const env = {
    ...RUNNER_ENV,
    SCAN_RESULT: "success",
    DOWNLOAD_RESULT: "success",
    HISTORY_RESULT: "success",
    GITLEAKS_COUNT: "0",
    VERIFIED_COUNT: "0",
    QUEUE_COUNT: "0",
  };
  for (const key of ["QUEUE_COUNT", "VERIFIED_COUNT", "GITLEAKS_COUNT"]) {
    assert.match(
      buildWeeklyMessage({ ...env, [key]: "" }, [clean, clean, clean, clean])?.text ?? "",
      /alert/,
    );
  }
});

test("weekly reports retain pip findings and flag approaching, expired or stale reviews", () => {
  const env = {
    ...RUNNER_ENV,
    SCAN_RESULT: "success",
    DOWNLOAD_RESULT: "success",
    HISTORY_RESULT: "success",
    GITLEAKS_COUNT: "0",
    VERIFIED_COUNT: "0",
    QUEUE_COUNT: "0",
    PIP_EXPIRES: "2027-02-06",
    PIP_ACCEPTED: "opal-client,opal-server",
  };
  const clean = parseImageReport({ ArtifactName: "x", Results: [{ Target: "alpine" }] });
  const report = (name: string, id = "CVE-2025-47273") =>
    parseImageReport({
      ArtifactName: name,
      Results: [
        {
          Target: "Python",
          Vulnerabilities: [
            {
              VulnerabilityID: id,
              Severity: "HIGH",
              PkgName: "setuptools",
              InstalledVersion: "70.3.0",
              FixedVersion: "78.1.1",
            },
          ],
        },
      ],
    });
  const reports = [clean, report("opal-client"), report("opal-server"), clean];
  const now = Date.parse("2026-12-22");
  const normal = buildWeeklyMessage(env, reports, now);
  assert.match(normal?.text ?? "", /Security notice/);
  assert.match(
    JSON.stringify(normal),
    /PER-22014.*Active.*2027-02-06.*Image advisories.*CVE-2025-47273/,
  );
  const near = buildWeeklyMessage(env, reports, Date.parse("2027-01-07"));
  assert.match(JSON.stringify(near), /warning:.*Expires soon/);
  const expired = buildWeeklyMessage(env, reports, Date.parse("2027-02-06"));
  assert.match(JSON.stringify(expired), /Security alert.*Expired/);
  const stale = buildWeeklyMessage({ ...env, PIP_ACCEPTED: "" }, [clean, clean, clean, clean], now);
  assert.match(JSON.stringify(stale), /Security alert.*Stale match/);
  const more = buildWeeklyMessage(env, [...reports.slice(0, 3), report("x", "other")], now);
  assert.match(more?.text ?? "", /Security alert/);
});
