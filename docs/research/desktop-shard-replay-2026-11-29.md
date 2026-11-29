# Replaying four desktop CI shards, 2026-11-29

Role: Non-normative CI timing investigation (S7s). Base: [`217561d6`](https://github.com/eric1234/adele/commit/217561d6f6343354c02940aa9abfedd4560d1a0c), after PR #291.

**Keep the existing desktop weights.** The candidate moved 153 of 157 files between shards. It shortened the predicted longest worker on the base commit on `main`, but lengthened it on the PR checkout of the **same tree**. No hosted run used the candidate and no workflow speedup was measured.

## Evidence and method

Six ordinary first attempts had the same ordered desktop selections and the same reported cases (path, full name including line breaks, outcome and skip reason): 3,909 passes and eight skips. Each adjacent PR/main pair checked out identical trees; PR rows below identify the actual merge checkout, not the event head. Runs #852-855 supplied the training data, but only #854-855 contributed to the normal Chat weight because PR #290 changed its Terminal preparation. The map was frozen before evaluating #856-857; PR #291 changed interaction preparation, not desktop selection.

| Run | Checkout | Last matrix job to finish | Time to green | Longest desktop worker: observed / replayed (s) |
| --- | --- | --- | ---: | ---: |
| [#852](https://github.com/eric1234/adele/actions/runs/46177156336) | `612216e7f4` (PR) | Desktop 1 | 13:02 | 369.2 / 367.3 |
| [#853](https://github.com/eric1234/adele/actions/runs/46187350903) | `890c58f0d7` (main) | Desktop 2 | 14:14 | 398.3 / 397.2 |
| [#854](https://github.com/eric1234/adele/actions/runs/46189403253) | `b3ca613248` (PR) | Desktop 4 | 14:05 | 378.2 / 359.4 |
| [#855](https://github.com/eric1234/adele/actions/runs/46211559894) | `b04b36b767` (main) | Terminal frontend | 11:58 | 461.1 / 445.8 |
| [#856](https://github.com/eric1234/adele/actions/runs/46216067902) | `284d8c6d90` (PR, holdout) | Desktop 4 | 15:00 | 430.0 / 449.6 |
| [#857](https://github.com/eric1234/adele/actions/runs/46219021748) | `217561d6f6` (main, holdout) | Interactions 1 | 11:35 | 378.6 / 339.6 |

Worker time is `START` to `PASS`, not the full job. With one file worker, charge the interval between named completions to the file of the *later* case. The first completion hides both Flutter startup and real suite work. Credit the first files (normal Chat, OpenAI startup, record Settings, durable Chat) **26.3 / 33.3 / 4.4 / 7.5 s**, respectively, from their median intervals when not first in earlier hosted runs. These are estimates that include file handoff, not isolated setup timings. Leave the rest of startup and the tail to `PASS` on the original runner in the table's replay. The reporter's pre-results spacer bounds first-suite work; it does not timestamp the end of native compilation.

For paths averaging at least 20 s in training, round the mean to the nearest ten-second unit; all others cost 1. Against the [base desktop map](https://github.com/eric1234/adele/blob/217561d6f6343354c02940aa9abfedd4560d1a0c/tools/adele.dart), the **entire rejected change** was normal Chat (14 to 12), durable Chat (4 to 3), Model Preset (3 to 2), buffered process (3 to 2), portable Git (4 to 3), and record Settings (5 to 4). Unchanged hints: OpenAI startup 7, Session Evaluator 4, prepared Console and record credential Settings 3 each, prepared Environment capability 2. Both maps used the same whole-file allocation: descending cost with path as the tiebreaker.

## Why not adopt it?

On #856 the runner-specific replay made the peak **19.6 s longer** and widened the fastest-to-slowest spread from 60.5 to 87.2 s. On #857 the peak was **39.1 s shorter** and the spread narrowed from 111.7 to 24.3 s (deltas before rounding).

Equalizing startup/tail across the four runners instead gave peaks 7.5 and 19.9 s shorter. Permuting those observed overheads gave changes ranging from -34.7 to +19.6 s and -39.1 to +21.8 s, respectively. On #856, crediting the full post-spacer interval to each first file flipped the equal-overhead result from 7.5 s shorter to 16.4 s longer.

Time to green above is run creation to last successful job, not the sum of occupied runner time. On #857 the four desktop jobs occupied **28.37 runner-min**, and the longest (Desktop 2) finished **99 s** before Interactions 1. The actual critical path was 32 s to matrix eligibility + 271 s waiting for that runner + 388 s on it + 4 s to the aggregate gate. A faster desktop worker there would not by itself have brought green forward.

The [case ownership audit](ci-desktop-test-ownership-2026-11-26.md#core-subdirectory-19) identifies a separate option: split the [Model Browser/OpenAI case in the measured checkout](https://github.com/eric1234/adele/blob/217561d6f6343354c02940aa9abfedd4560d1a0c/app/test/core/openai_model_browser_cases.dart) by what it tests. Such a split needs its own coverage and cost comparison.
