#!/usr/bin/env bash

# Source .bashrc if it exists, since bash does not do it by default
if [ -f "$HOME/.bashrc" ]; then
    . "$HOME/.bashrc"
fi
# Non-interactive login shells return from .bashrc before it sets PATH.
case $- in
    *i*) ;;
      *)
        if [ -r "$HOME/.path" ]; then
            . "$HOME/.path"
        fi
        ;;
esac
