# BWI Deployment Controller

Promotes approved release tags of Basin Water Intelligence to staging and production. Contains no application code and no secrets.

- Releases are listed in `releases/<target>.json`, and every deploy needs approval in that target's environment.
- Operating notes are kept privately by the maintainers.
- Tests: `bash tests/run.sh`

License: MIT
