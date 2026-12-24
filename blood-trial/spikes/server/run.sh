#!/bin/zsh
# usage: run.sh LOG [VAR=value ...]   starts the server in the background and prints its pid
cd ${0:h}/ledgerd; log=$1; shift
env "$@" ./ledgerd-bin ledgerd.toml > $log 2>&1 & echo $!
