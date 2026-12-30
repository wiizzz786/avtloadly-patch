#!/bin/sh
# Double-clickable macOS Finder launcher for avtloadly-patch (originally bitxeno/atvloadly).
set -u
cd "$(dirname "$0")" || exit 1

if [ $# -gt 0 ]; then
  ./setup.sh "$@"
  RC=$?
  echo ""
  printf "Press Enter to close..."
  read -r _
  exit "${RC}"
fi

echo "=================================================================="
echo "  avtloadly-patch - macOS Launcher"
echo "  (Originally created by bitxeno / bitxeno/atvloadly)"
echo "=================================================================="
echo ""
echo "  1. Start with Docker Desktop + Auto-Updates (Recommended)"
echo "  2. Patch Native App + Auto-Updates (No Docker)"
echo "  3. Run Self-Test + Live Apple Handshake (--doctor --test-apple)"
echo "  4. Start with Docker Desktop (No Auto-Updates)"
echo "  5. Quit"
echo ""
printf "Choose an option [1-5] (default 1): "
read -r CHOICE
[ -z "${CHOICE}" ] && CHOICE=1

RC=0
case "${CHOICE}" in
  1) ./setup.sh || RC=$? ;;
  2) ./setup.sh --native-mac || RC=$? ;;
  3) ./setup.sh --doctor --test-apple || RC=$? ;;
  4) ./setup.sh --no-auto-update || RC=$? ;;
  5) exit 0 ;;
  *) echo "Invalid choice: ${CHOICE}"; RC=1 ;;
esac

echo ""
printf "Press Enter to close..."
read -r _
exit "${RC}"
