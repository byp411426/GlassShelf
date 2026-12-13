#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc Sources/GlassShelf/{Store,Directories,Browser,Transfer,Settings,FolderCard,Collections,CollectionCard}.swift Tests/GlassShelfTests/TransferTests.swift -o .build/transfer-tests
.build/transfer-tests
