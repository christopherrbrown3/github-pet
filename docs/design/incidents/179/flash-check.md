# Flash screening for incident motion

Run on macOS with Swift and a directory of opaque, fully composited PNGs at constant cadence. Use zero-padded filenames and equal raster dimensions. Include the visible background and nearby synchronized effects in the composite. Run each background, appearance and display size separately.

```sh
swift docs/design/incidents/179/flash-check.swift ./frames 40 256 256 --loop
swift docs/design/incidents/179/flash-check.swift --self-test
```

The two dimensions are the displayed width and height in macOS points for the entire PNG. Use `--loop` for repeating playback. For a one-shot animation, include its actual entry and exit states in the sequence. The decoder converts the PNG to 8-bit sRGB and rejects transparency.

The checker computes relative luminance from linear sRGB. It records a general transition when the difference reaches 0.10 and the darker sample is below 0.80. For red it uses the WCAG 2.1 working definition requested for #179. A transition needs an endpoint with red at least 80% of the sum of linear RGB and a change of at least 20 in the clamped red-minus-green-minus-blue score scaled by 320. WCAG 2.2 uses a CIE 1976 chromaticity-distance test for red and needs a separate evaluation. [WCAG 2.1 thresholds](https://www.w3.org/TR/WCAG21/#dfn-general-flash-and-red-flash-thresholds) · [WCAG 2.2 thresholds](https://www.w3.org/TR/WCAG22/#dfn-general-flash-and-red-flash-thresholds)

At each pixel and for each flash type, the checker pairs opposing qualifying frame-to-frame transitions without reusing a transition within a window. It evaluates half-open one-second windows beginning at each frame transition. Those starts cover all distinct maximal sets of transitions at fixed cadence. Loop mode includes last-to-first transitions and repeats short cycles as many times as the window requires.

JSON goes to stdout and the one-line result to stderr. The JSON reports the maximum per-pixel window count for each flash type, the maximum area fraction of pixels with any pair in a window, and the maximum area fraction of pixels exceeding three pairs of either type in a window. The latter counts each pixel once per window. Exit 0 indicates a screening pass, exit 1 indicates an over-limit area above 25% of the reference field, and exit 2 indicates invalid input or a self-test failure.

## Interpreting the area estimate

W3C describes a 341 × 256 pixel rectangle at 1024 × 768 as a reference approximation for a ten-degree field at typical viewing distances. This checker divides the summed flashing area by that rectangle, treating one macOS point as one reference pixel. PNG raster density cancels in the area calculation. Actual visual angle depends on display scaling, physical size, and viewing distance. For composites larger than the reference rectangle, the total can exceed 100% because the checker sums across the whole canvas. [W3C explanation of the reference field](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html)

The area estimate pools over-limit pixels across a window, so it can count effects that occur at different instants or lie in different ten-degree fields. The sampled transition method can miss gradual ramps made of individually subthreshold changes, intermediate frames, and flashes distributed across locations where no individual pixel exceeds three pairs. This screening result applies to the supplied sampled composite and area model. Evaluate those cases, playback timing and physical viewing geometry separately before using the small-area exception for acceptance.
