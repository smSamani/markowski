#!/usr/bin/env bash
# Exercise the Foundation-only document and agent code without an Apple SDK.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$root"
mkdir -p "$scratch/Sources" "$scratch/MarkViewTests"
cp -R TestDocuments "$scratch/"
cp MarkViewTests/{AIOperationTests,DocumentModelTests}.swift "$scratch/MarkViewTests/"
cp MarkView/Models/Document/RichDocumentModel.swift MarkView/Services/Document/{DocumentOperation,MarkdownDocumentParser,MarkdownDocumentSerializer}.swift MarkView/Services/{AI/AIDocumentOperations,Diff/DiffEngine}.swift "$scratch/Sources/"
# These declarations share source files with native UI and network types in Xcode.
# Build their production definitions; leave the XCTest files and fixtures intact.
{ echo 'import Foundation'; sed -n '/^enum AIPromptBuilder {/,$p' MarkView/Services/AI/AIProvider.swift; } > "$scratch/Sources/Prompt.swift"
{ echo 'import Foundation'; sed -n '/^struct DocumentTemplate:/,$p' MarkView/Views/Editing/DocumentStarterView.swift; } > "$scratch/Sources/Template.swift"
{ echo 'import Foundation'; sed -n '/^struct AIEditProposal:/,/^}/p; /^extension AIEditProposal {/,/^}/p' MarkView/Models/AIModels.swift; } > "$scratch/Sources/Proposal.swift"
cat > "$scratch/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "MarkViewCoreChecks", targets: [
    .target(name: "MarkView", path: "Sources"),
    .testTarget(name: "MarkViewTests", dependencies: ["MarkView"], path: "MarkViewTests")
])
SWIFT
swift test --package-path "$scratch" -j 3
