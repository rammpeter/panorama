# Notes for files in public dir

## viz-standalone.js
This is a GraphViz implementation for Javascript

To get the current release get the npm package from https://github.com/mdaines/viz-js

- `npm pack @viz-js/viz@<version>` and extract the downloaded tgz file
- copy the file package/dist/viz-global.js (up to 3.2: lib/viz-standalone.js) to public/viz-standalone.js
- the file defines the global variable Viz for use in the browser, for tests with Node use package/dist/viz.cjs

Current version: 3.31.0 (Graphviz 16.1.0)

This file is lazy loaded by JS method ensureGraphVizLoaded if needed