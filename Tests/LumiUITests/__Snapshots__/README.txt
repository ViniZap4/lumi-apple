Baselines for Tests/LumiUITests/Render/SnapshotTests.swift.

Record them from the CI macOS image, not a local Mac (fonts differ
between macOS versions): download the "lumi-snapshots" artifact of a
green GitHub CI run, review the PNGs and commit them here with the same
names. LUMI_RECORD_SNAPSHOTS=1 swift test --filter SnapshotTests writes
them directly (only on the CI image). A view without a baseline renders
and passes; with one, more than 1% of differing pixels fails.
