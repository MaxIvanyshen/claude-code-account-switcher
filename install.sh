#!/usr/bin/env bash
# Install ccs (Claude Code Account Switcher)

set -euo pipefail

INSTALL_DIR="${HOME}/.local/bin"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Colors
GREEN='\033[0;32m'
CYAN='\033[0;36m'
DIM='\033[2m'
BOLD='\033[1m'
NC='\033[0m'

echo -e "${BOLD}Installing ccs...${NC}"

# Create install dir if needed
mkdir -p "$INSTALL_DIR"

# Copy the script
cp "${SCRIPT_DIR}/ccs" "${INSTALL_DIR}/ccs"
chmod +x "${INSTALL_DIR}/ccs"

echo -e "${GREEN}Installed to ${INSTALL_DIR}/ccs${NC}"

# Check if install dir is in PATH
if [[ ":$PATH:" != *":${INSTALL_DIR}:"* ]]; then
  echo ""
  echo -e "${CYAN}Add this to your ~/.zshrc to put ccs in your PATH:${NC}"
  echo -e "  export PATH=\"\$HOME/.local/bin:\$PATH\""
fi

echo ""
echo -e "${DIM}Optional: Add shell integration to auto-switch when running 'claude':${NC}"
echo -e "  echo 'eval \"\$(ccs shell-init)\"' >> ~/.zshrc"
echo ""
echo -e "${GREEN}Done!${NC} Run ${CYAN}ccs help${NC} to get started."
