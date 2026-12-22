# Chart maintenance

- Read [CONTRIBUTING.md](CONTRIBUTING.md) and check the current context before cluster tests.
- Keep defaults, [schema](values.schema.json), templates, examples and render tests in sync.
- Preserve existing resource names and selectors during upgrades. Test both single-component
  configurations, default installation and a disabled database when editing templates.
- Run `prek run --all-files`, `test/linter/test.sh` and `test/render/test.sh`. Run the matching
  workflow or release checks for changes to automation. Inspect generated manifests privately.
- Use release-scoped names. Keep credentials out of fixtures, reviews, logs and generated files.
- Keep the chart version at `0.0.0` in source. Never create a release or tag during a PR check.
