# AI collaborators

| Tool or interface | Typical role | Where usage is counted |
| --- | --- | --- |
| ChatGPT | Repository Q&A and interactive collaboration | Check the ChatGPT account's usage. Confirm whether the selected Codex setup draws from the same allowance before treating them as separate budgets. |
| Codex CLI | Repository inspection and coding from a local checkout | Record the configured provider and the allowance or billing account used for the run. |
| GitHub Copilot | Dependency review in IntelliJ, Haskell work in the CLI, and cloud sessions | Record the credits shown for the request. See the [Copilot setup](../.github/copilot/README.md). |
| ZeroShot | Launches and coordinates workers on the development machine | Record ZeroShot as the orchestrator and attribute model usage to the worker's provider. |
| Flexible Haskell in IntelliJ IDEA | Haskell-focused repository work in the IDE | Record the AI service used by the session. The usage meter is unverified. |
| ChatGPT in IntelliJ IDEA | Interactive AI collaboration from the IDE | Record the connected provider and account. The usage meter is unverified. |

Record the interface, worker or model when known, and reported usage for each experiment. Count each model charge once, even when both an orchestrator and a worker report it.

[ZeroShot source repository](https://github.com/the-open-engine/zeroshot)
