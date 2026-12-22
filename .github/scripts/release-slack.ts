import {
  codeSpan,
  contextBlock,
  ended,
  escapeMrkdwn,
  header,
  type Io,
  jobResult,
  processIo,
  runContext,
  runStep,
  section,
} from "#ci/slack.ts";

export const SECRET_NAME = "PERMITIO_RND_SLACK_WEBHOOK_URL";
const JOBS = ["check", "test", "build", "publish", "verify"] as const;

/** Publication is complete only after an independent pull from Pages succeeds. */
export async function main(io: Io): Promise<number> {
  return runStep(io, async () => {
    const ctx = runContext(io.env);
    const steps = JOBS.map((name) => ({
      name,
      result: jobResult(io.env, name.toUpperCase() + "_RESULT"),
    }));
    const ok =
      steps.every((step) => step.result === "success") && /^\d+\.\d+\.\d+$/.test(ctx.branch);
    const title = ok ? "OPAL Helm chart published" : "OPAL Helm chart release incomplete";
    const text = `${title} · ${escapeMrkdwn(ctx.repo)} · ${codeSpan(ctx.branch)}`;
    const guide = `${ctx.repoUrl}/blob/${ctx.branch}/README.md#install-a-published-version`;
    const detail = ok
      ? `<${ctx.repoUrl}/releases/tag/${ctx.branch}|GitHub release> · ` +
        `<${guide}|Installation and migration steps>`
      : steps.map((step) => `${step.name} ${ended(step.result)}`).join(" · ");
    return {
      secretName: SECRET_NAME,
      what: "the chart release result",
      notConfigured: `Set ${SECRET_NAME} to receive release results.`,
      payload: {
        text,
        blocks: [header(title), section(`${codeSpan(ctx.branch)} · ${detail}`), contextBlock(ctx)],
        unfurl_links: false,
        unfurl_media: false,
      },
    };
  });
}
if (import.meta.main) process.exitCode = await main(processIo());
