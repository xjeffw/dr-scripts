#!/usr/bin/env bash
# Installs this dr-scripts checkout into the DR Lich install's scripts folder.
set -euo pipefail

lichdr=~/.local/share/lich-manager/lich-5.dr

# Copy from this checkout no matter where the script is run from.
cd "$(dirname "$0")"

# spec/ is not installed: Lich doesn't run it, and copying it over Lich's own
# spec/ replaced Lich's spec_helper.rb with this repo's.
cp -r ./*.lic data profiles "$lichdr/scripts/"
