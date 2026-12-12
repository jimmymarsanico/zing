# Sourced by the other scripts.
#
# If the selected Xcode cannot run (most often: its license has not been
# accepted since an OS update, which makes swift, git and friends exit with
# an error), fall back to the Command Line Tools when they are installed.
if [ -z "${DEVELOPER_DIR:-}" ] && ! swift --version >/dev/null 2>&1; then
  if [ -x /Library/Developer/CommandLineTools/usr/bin/swift ]; then
    echo "==> Default toolchain is unavailable; using the Command Line Tools"
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
fi
