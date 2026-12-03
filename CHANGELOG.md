# Changelog

All notable changes to Canopy are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `canopy/core/text/wrap`, exported by `canopy`: the word wrapper Paragraph
  uses, as `wrappedRows`, `wrapLine`, `wrap`, `wrappedHeight` and `toLine`.
  Each `WrappedLine` records the source grapheme index of its first cell in
  `start`.

### Changed

- **Breaking:** `canopy/internal/widgets/reflow` moved to
  `canopy/core/text/wrap`, and `ReflowLine` is now `WrappedLine`.
  Migration: import `canopy` or `canopy/core/text/wrap` and rename the type.
