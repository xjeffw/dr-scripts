#!/usr/bin/env bash
# Installs this dr-scripts checkout into the DR Lich install's scripts folder.
#
# The Arcana daemon does the same install whenever it starts (from its own clone,
# <lich-manager>/dr-scripts, or from --dr-scripts-dir), and also backs up files edited in the
# install before replacing them. To install from this checkout that way, run
#   arcana lich setup --game dr --dr-scripts-dir <this checkout>
# which also refreshes the rest of the DragonRealms setup.
set -euo pipefail

# The same lich-manager directory Arcana uses.
lichdr="${ARCANA_LICH_MANAGER_DIR:-$HOME/.local/share/lich-manager}/lich-5.dr"
if [[ ! -d "$lichdr/scripts" ]]; then
  echo "install.sh: $lichdr/scripts does not exist; start Arcana once to set it up" >&2
  exit 1
fi

# Copy from this checkout no matter where the script is run from.
cd "$(dirname "$0")"

# spec/ is not installed: Lich doesn't run it, and copying it over Lich's own
# spec/ replaced Lich's spec_helper.rb with this repo's.
cp -r ./*.lic data profiles "$lichdr/scripts/"
