/** Render the real messages and their shell fallbacks using only offline, synthetic inputs. */
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { main as release, SECRET_NAME as RND } from "#ci/release-slack.ts";
import { main as security, SECRET_NAME as SECURITY } from "#ci/security-slack.ts";
import { runFailedStep } from "#ci/run-failed-step.ts";
import { posted, recordingIo, RUNNER_ENV, WEBHOOK } from "#ci/slack-testing.ts";
import { type SlackPayload, validatePayload } from "#ci/slack.ts";

export const MESSAGES = [
  { name: "security", workflow: "security.yml", job: "notify", main: security, secret: SECURITY },
  { name: "release", workflow: "release.yaml", job: "notify", main: release, secret: RND },
] as const;
const hostile = "<!channel> @here *_~` & " + "a".repeat(280);

export async function buildPreviews(): Promise<Map<string, SlackPayload | null>> {
  const previews = new Map<string, SlackPayload | null>();
  const dir = await mkdtemp(join(tmpdir(), "opal-reports-"));
  try {
    const clean = { ArtifactName: "test", Results: [{ Target: "alpine" }] };
    for (let i = 1; i <= 4; i++) {
      await writeFile(join(dir, `image-${i}.json`), JSON.stringify(clean));
    }
    for (const entry of MESSAGES) {
      const cases = ["success", "failure", "cancelled", "fallback", "worst-case"];
      if (entry.name === "security") cases.push("notice", "verified", "mixed", "missing");
      for (const scenario of cases) {
        const worst = scenario === "worst-case";
        const failure = ["failure", "cancelled"].includes(scenario);
        const state = failure ? scenario : "success";
        const incident = worst || scenario === "mixed";
        const report = incident
          ? {
              ArtifactName: "test",
              Results: [
                {
                  Target: "alpine",
                  Vulnerabilities: Array.from({ length: 23 }, (_, i) => ({
                    VulnerabilityID: "CVE-TEST-" + i,
                    PkgName: worst ? hostile : "demo",
                    InstalledVersion: "1",
                    FixedVersion: "2",
                    Severity: i === 22 ? "CRITICAL" : "HIGH",
                  })),
                },
              ],
            }
          : clean;
        await writeFile(join(dir, "image-1.json"), JSON.stringify(report));
        const env = {
          ...RUNNER_ENV,
          [entry.secret]: WEBHOOK,
          GITHUB_EVENT_NAME: "push",
          GITHUB_REF_NAME: worst ? hostile : entry.name === "release" ? "1.2.3" : "master",
          CHECK_RESULT: "success",
          TEST_RESULT: "success",
          BUILD_RESULT: "success",
          PUBLISH_RESULT: state,
          VERIFY_RESULT: failure ? "skipped" : "success",
          REPORT_DIR: failure || scenario === "missing" ? join(dir, "absent") : dir,
          SCAN_RESULT: state,
          HISTORY_RESULT: state,
          DOWNLOAD_RESULT: failure ? "skipped" : "success",
          GITLEAKS_COUNT: failure ? "" : scenario === "notice" ? "1" : "0",
          VERIFIED_COUNT: failure ? "" : scenario === "verified" ? "1" : "0",
          QUEUE_COUNT: "2",
          OLDEST_DAYS: "10",
        };
        const { io, recorded } = recordingIo(env);
        const run = scenario === "fallback" ? runFailedStep(entry.workflow) : entry.main;
        const code = await run(io);
        if (code || recorded.calls.length > 1)
          throw new Error(`${scenario} ${recorded.lines.join(" ")}`);
        const [payload] = posted(recorded);
        previews.set(`${entry.name}--${scenario}`, payload ? validatePayload(payload) : null);
      }
    }
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
  return previews;
}

if (import.meta.main) {
  const output = join(import.meta.dirname, "slack-previews");
  await mkdir(output, { recursive: true });
  for (const [name, payload] of await buildPreviews()) {
    const json = JSON.stringify(payload, null, 2);
    await writeFile(join(output, name + ".json"), json + "\n");
    if (payload)
      console.log(name, "https://app.slack.com/block-kit-builder/#" + encodeURIComponent(json));
  }
}
