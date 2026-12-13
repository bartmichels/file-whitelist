check: validate-own-structure test

validate-own-structure:
    bash file-whitelist --use-git-ignore

test:
    bash tests/run.sh
