#!/bin/bash
# Stops the agent and keeps it from starting at login. Nothing is deleted
# (certificate and paired clients stay). Turn it back on with enable.sh.
LABEL="io.github.luisdemarchi.deskflow-files"
launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
launchctl disable "gui/$(id -u)/$LABEL"
echo "deskflow-files disabled: nothing is listening on the network."
