# Layout oracle

Clone facebook/yoga v3.2.1 into build/yoga. Run npm install --ignore-scripts
--prefix build/flex yoga-layout@3.2.1 and node tools/flex/generate.mjs from
the project root. The importer evaluates 20 flat flex, distribution and alignment
cases. Nested and measured Canopy-specific cases are tested separately.
