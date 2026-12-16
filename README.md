# file-whitelist

Command line tool to check files in a directory against a whitelist.

## Whitelist file

Declare the whitelist in a file named `.file-whitelist`. Supports glob patterns and
indentation for directory-scoped patterns. Multiple `.file-whitelist` files may exist.
Files must be allowed by each whitelist walking up to the directory where the command
is run.

Example:

```
.file-whitelist
.gitignore
src/main/java/com/
    **/*.java
```

## CLI

Commands:

* `file-whitelist`
* `file-whitelist init`: Generate a `.file-whitelist`

Command options:

* `--allow-zero-match-rules`: Do not fail when a rule matches zero files, default false.
* `--allow-redundant-rules`: Do not fail when a rule matches zero files not already matched by preceding rules, default false.
* `--use-git-ignore`: Consider only files matched by `git ls-files --exclude-standard`.
* `--root`: Directory to check, default the working directory.

## Installation

### cURL

Linux:

```
curl -sL -o file-whitelist https://github.com/bartmichels/file-whitelist/releases/latest/download/file-whitelist-linux-amd64 && chmod +x file-whitelist && ./file-whitelist
```

MacOS:

```
curl -sL -o file-whitelist https://github.com/bartmichels/file-whitelist/releases/latest/download/file-whitelist-darwin-arm64 && chmod +x file-whitelist && ./file-whitelist
```

Windows: download `file-whitelist-windows-amd64.exe` from the
[releases page](https://github.com/bartmichels/file-whitelist/releases) and run it.

### Go

```
go install github.com/bartmichels/file-whitelist@latest
```

### GitHub Actions

```yaml
- uses: bartmichels/file-whitelist@v1
```

## Benchmarks

See [benchmarks.md](benchmarks.md).

## Related tools

* [ls-lint](https://github.com/loeffel-io/ls-lint)
* [directory-validator](https://www.npmjs.com/package/directory-validator)
