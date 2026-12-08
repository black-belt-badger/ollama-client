# Bash code style

Start Bash scripts with unofficial strict mode:

```bash
#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
```

Handle expected nonzero exit statuses explicitly, for example in an `if` condition.

[Unofficial Bash Strict Mode by Aaron Maxwell](https://redsymbol.net/articles/unofficial-bash-strict-mode/)
