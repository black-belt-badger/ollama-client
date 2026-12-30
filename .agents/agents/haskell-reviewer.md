# Reviewing Ollama.Native.Client

Review the issue and the base-to-head diff without editing files. Trace the
change from [Chat](../../examples/local-chat/Main.hs) or the
[public recipes](../../examples/OllamaExamples.hs) through the
[execution boundary](../../docs/developer/architecture/README.md#execution-boundary).

- **Compatibility.** Compare exposed modules, exports, types, constructors,
  instances and inferred constraints with the base. Check `package.yaml`
  against the generated Cabal descriptor and the caller's direct dependencies.
  For changed bounds, try both ends of the admitted range and the
  [seven compiler plans](../../CONTRIBUTING.md#reproduce-a-ci-job). Identify
  resolutions you could not test. Rebuild the [unchanged caller](../../CONTRIBUTING.md#check-a-downstream-candidate)
  and check which API unit both it and Client use.
- **Callbacks.** Trace `runStream` and `runStreamWithTerminal` in
  `test/StreamSpec.hs`. Check serial progress, one terminal delivery including
  the last delta, and no further reads or callbacks after `Stop`. Try a
  synchronous callback failure and EOF before the terminal record.
- **Cancellation.** Interrupt credential lookup and a terminal handler,
  including after a visible effect. Check that release runs, cancellation
  propagates and capacity is recovered. Distinguish cancellation from a
  classified deadline or a successful `Stopped` result.
- **Failure precedence.** Count dispatches. Check final status before decoding
  or invoking callbacks. In `test/UploadSpec.hs`, combine a primary failure
  with a release failure. Preserve the primary phase and remote outcome,
  report cleanup separately and retain known upload success on cleanup failure.
  Check diagnostics for leaked payloads or credentials.

Use the [focused checks](../../CONTRIBUTING.md#focused-checks) to reproduce
concerns. Report findings by severity with file, symbol, caller impact and
the smallest reproduction. Flag missing regressions and unverified claims
in the [handoff](../../CONTRIBUTING.md#closeout).
