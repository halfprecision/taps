# Taps Sandbox Browser-Control Benchmark Report

- Date:
- Commit:
- Environment: Docker / Podman, Linux / macOS, display size
- Browser build:
- Fixture server: loopback-only, ephemeral port
- Modes compared: `hybrid_atspi_vision` (AT-SPI2 tree + screenshot + xdotool) vs `screenshot_only`

## Summary

| Mode | Tasks | Successes | Success rate | Avg duration (ms) | Avg steps | Avg attempts | Input tokens | Output tokens |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `hybrid_atspi_vision` |  |  |  |  |  |  |  |  |
| `screenshot_only` |  |  |  |  |  |  |  |  |

## Per-task results

| Task | Fixture | `hybrid_atspi_vision` | Steps | Tokens | `screenshot_only` | Steps | Tokens | Notes |
| --- | --- | --- | ---: | ---: | --- | ---: | ---: | --- |
| Registration form | `01-form.html` |  |  |  |  |  |  |  |
| Native and ARIA dropdowns | `02-dropdown.html` |  |  |  |  |  |  |  |
| Accessible modal | `03-modal.html` |  |  |  |  |  |  |  |
| Dynamic SPA list | `04-spa-list.html` |  |  |  |  |  |  |  |
| Shadow DOM ARIA controls | `05-shadow-aria.html` |  |  |  |  |  |  |  |

## Observations

- AT-SPI tree quality and missing roles:
- Coordinate accuracy and click targeting:
- Shadow DOM visibility in the accessibility tree:
- Failure recovery and retries:
- Token and latency trade-offs:
- Recommended hybrid policy for the next phase:

## Reproduction

```bash
cd sandbox
bun install
bun run bench -- --mode dry-run
bun run bench -- --mode live
bun run bench -- --mode dry-run --json
```

Record the output of the chosen mode together with the fixture list and any deviations from the standard display and timeout settings.
