# Tool output shaping (progress bars and long command output)

`rlm_output` is the runtime's pure text-shaping seam for shell/process tool
output. It exists to save model tokens without changing durable tool results,
capabilities, authority, schemas, or effect accounting.

## Research input: Oppi and the harness-leaderboard findings

[Oppi](https://github.com/huggingface/oppi) is a Pi plugin built from harness
leaderboard trajectory analysis (see the
[Hugging Face write-up](https://huggingface.co/blog/harness-hub/introducing-oppi-a-pi-plugin-optimized-for-the-har)).
Its output-shaping findings and how `prolog-rlm` supports them:

| Oppi finding | `prolog-rlm` support |
| --- | --- |
| Progress bars waste tokens because every `\r` frame is kept; keep only the text after the last `\r` on each line | Implemented: `rlm_output:collapse_carriage_returns/2` and automatic collapse in provider-visible native tool result messages (`rlm_native_tool:result_message/3`) |
| Long output should keep 1/3 head and 2/3 tail, cut on line boundaries, with a marker giving omitted chars/lines and the saved full-output path plus `grep -n` / `sed -n` hints | Implemented: `rlm_output:truncate_middle/3,4` and `rlm_output:shape_command_output/3` (default 12,000-char content budget, optional `full_output_path/1`) |
| A default per-command timeout should be stated in the result, and a timeout should stop only the foreground command so background servers survive | Process execution belongs to external `process` tool packs, not core (`docs/external-tool-libraries.md`, `docs/prolog-agent-roadmap.md`). `rlm_output` intentionally does not create or manage processes; packs should apply the timeout/foreground-stop policy and expose it in their result |
| Output should go to a file rather than a pipe so background jobs cannot block a call or die of SIGPIPE | External process-pack responsibility; when output is truncated, pass the full-output path to `shape_command_output/3` so the model gets the file/grep/sed hints |
| Images should be labeled with their filename | Downstream/image-capable tool and provider work, not part of this text-shaping slice |
| Edits should return a diff/snippet instead of a bare "success"; writes should report what changed | External edit/write tool-pack responsibility; core tool results are tool-defined schemas |
| Accept argument aliases (`file_path`, `old_string`, `cmd`, ...) and make missing-argument errors list every parameter | Not adopted in core: `rlm_tool` deliberately fails closed on schema mismatches. External tool packs may add aliases in trusted preflight handlers while preserving canonical schemas |
| Keep the system prompt/tool schemas small and list only available tools | Owned by the canonical prompt compiler and downstream product profiles, not this slice |
| Do not stream every tool output chunk into events | Existing runtime behavior: tool results are returned as bounded canonical observations, not streamed updates |

## Invariants

- Shaping is **provider-visible projection**. The durable `native_tool_result`
  value, trace, and context payload keep their original data; only the rendered
  tool message content collapses carriage returns.
- `rlm_output` is pure: it performs no I/O, process execution, authority
  checks, capability grants, or persistence.
- A lone `\r` is a progress-frame rewrite; `\r\n` is a line ending and becomes
  `\n`. Each line's visible frame is the last non-empty `\r`-separated segment.
- Truncation keeps the first third and final two thirds of the content budget
  on line boundaries, emits an explicit omission marker with character/line
  counts, and never silently drops data: callers with a full-output file pass
  `full_output_path(Path)` for `grep -n` and `sed -n` hints.
- Invalid limits/options fail with a structured
  `output_fault(invalid_integer(...))`, `output_fault(invalid_option(...))`, or
  `output_fault(expected_text(...))` term.

## API

```prolog
?- rlm_output:collapse_carriage_returns("10%\r50%\r100%\n", Text).
Text = "100%\n".

?- rlm_output:truncate_middle(Text, 12000, Shaped).
% Shaped = output_truncation{text:..., truncated:true, total_chars:...,
%                            total_lines:..., omitted_chars:...,
%                            first_omitted_line:..., last_omitted_line:...,
%                            full_output_path:none}.

?- rlm_output:shape_command_output(
       RawOutput,
       [max_chars(12000), collapse_carriage_returns(true),
        full_output_path("/tmp/run.full.log")],
       Shaped).
```

`shape_command_output/3` options are closed:

| Option | Default | Meaning |
| --- | --- | --- |
| `max_chars(N)` | `12000` | Positive content-character budget for head + tail; the omission marker is additional |
| `collapse_carriage_returns(Bool)` | `true` | Collapse `\r` progress frames before measuring/truncating |
| `full_output_path(Path)` | `none` | Path included in the omission marker with `grep -n` / `sed -n` hints |

## Integration points

- `rlm_native_tool:result_message/3` renders direct-mode tool results and
  collapses carriage returns in every string leaf of the provider-visible JSON
  copy. Raw tool results are untouched.
- External `process`/shell tool packs should call
  `rlm_output:shape_command_output/3` on captured stdout/stderr before returning
  the model-visible output, saving the complete output before truncation when a
  `full_output_path` is supplied.
- Typed-plan tool values are serialized by the plan/runtime adapter; process
  packs that need the same saving there should shape the value they return or
  call the helper directly.

## Tests

`test/rlm_output_test.pl` covers progress-frame collapse (including empty
frames and CRLF preservation), nested JSON value collapse, line-boundary
middle truncation, omission-marker/path hints, default and disabled options,
and invalid input faults. `test/rlm_native_tool_test.pl` verifies provider tool
result messages collapse frames while leaving the durable result unchanged.
