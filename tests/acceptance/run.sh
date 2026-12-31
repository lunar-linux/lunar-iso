#!/usr/bin/env bash
# run.sh FILE - run one test file of this repository as root in a privileged
# container. Exit status: 0 PASS, 1 FAIL, 3 the harness could not run it.
#
# Tests that use loop devices or device-mapper run one at a time (a lock
# inside the container VM, so waiting for it doesn't count against the 60 s
# of the test). A file with the line "# lunar-test: parallel" needs no lock.
set -u
IMAGE=lunar-iso-storage-test

harness() { echo "HARNESS ERROR: $*" >&2; exit 3; }

[ $# -eq 1 ] || harness "usage: run.sh FILE"
HERE=$(cd "$(dirname "$0")" && pwd -P) || harness "can't find run.sh"
REPO=$(cd "$HERE/../.." && pwd -P) || harness "can't find the repository"
FILE=$1
[ -f "$FILE" ] || FILE=$REPO/$1
[ -f "$FILE" ] || harness "$1 not found"
FILE=$(cd "$(dirname "$FILE")" && pwd -P)/$(basename "$FILE")
case $FILE in
  "$REPO"/*) REL=${FILE#"$REPO"/} ;;
  *) harness "$FILE is not in $REPO" ;;
esac
MODE=locked
if grep -q '^# lunar-test: parallel$' "$FILE"; then MODE=parallel; fi

if ! docker image inspect "$IMAGE" > /dev/null 2>&1; then
  docker build -t "$IMAGE" "$HERE" >&2 || harness "can't build $IMAGE"
fi

docker run --rm --privileged -v /dev:/dev -v /lib/modules:/lib/modules:ro \
  -v "$REPO":/repo:ro --tmpfs /work:exec "$IMAGE" bash -c '
    if [ -z "$(ls -A /repo 2> /dev/null)" ]; then
      echo "HARNESS ERROR: /repo is empty in the container: docker does not mount this host path" >&2
      exit 3
    fi
    exec bash /repo/tests/acceptance/inner.sh "$@"' inner "$MODE" "/repo/$REL"
rc=$?
case $rc in
  0|1|3) exit $rc ;;
  *) harness "docker run exited with $rc" ;;
esac
