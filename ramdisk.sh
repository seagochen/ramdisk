#!/bin/sh
# Run the ramdisk CLI from its checkout, including when invoked through a symlink.
here=$(dirname -- "$(readlink -f -- "$0")")
PYTHONPATH="$here${PYTHONPATH:+:$PYTHONPATH}" exec python3 -m ramdisk "$@"
