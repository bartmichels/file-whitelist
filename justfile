check: validate-own-structure test

validate-own-structure:
    bash file-whitelist.sh --use-git-ignore

test:
    bash tests/run.sh
