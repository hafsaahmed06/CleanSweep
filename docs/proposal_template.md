# CSE 210 Operating Systems Lab Project Proposal

## Project title

****

## Team and course details

- Course / section:
- Instructor:
- Lab section:
- Submission date:
- Team members (name, student ID):

## 1. Problem statement

Describe the practical problem of understanding and managing disk usage in
user-controlled directories. Explain why large files, stale files, temporary
files, and duplicate content can be difficult to identify manually. State who
the intended users are and the environments in which the tool will be used.

**Proposed problem statement:** Users need a transparent way to inspect
selected directories and identify potential cleanup candidates without
accidentally deleting protected system, home, or project data. CleanSweep
provides read-only discovery, a reviewable flat-file queue, and guarded
per-item cleanup requiring explicit approval.

## 2. Objectives and measurable outcomes

- Inspect configured directories for large, old, temporary, and empty items.
- Summarize filesystem and target-directory usage.
- Identify duplicate file contents by grouping exact file sizes before hashing
  candidates.
- Let users review and maintain a persistent cleanup queue before execution.
- Reject unsafe paths and require an explicit confirmation token before real
  cleanup.
- Record scan, queue, and cleanup activity in plain-text audit and report files.
- Demonstrate Bash, processes, file metadata, permissions, path resolution,
  pipelines, and safe use of system utilities.

Define project-specific success criteria, such as the fixture cases that must
be found, the safety cases that must be rejected, and the cleanup results that
must be recorded.

## 3. Scope and constraints

### In scope

- GNU/Linux systems, Bash, GNU utilities, and configured target directories.
- File visibility and duplicate detection.
- Flat-file state, queue, audit, and report data.
- Preview followed by explicitly confirmed, non-recursive removal.

### Out of scope

List any excluded work, such as automatic background cleanup, package-cache
management, filesystem repair, a graphical interface, network storage
management, or recovery of already deleted data.

### Constraints and assumptions

- No external database is used.
- The user has permission to inspect and modify selected targets.
- The target filesystem and installed GNU tools behave as expected.
- Configuration files are trusted executable Bash input.
- Safety checks lower risk but cannot eliminate every race caused by concurrent
  filesystem changes.

## 4. Proposed architecture

```text
                +------------------------------+
                | cleansweep.sh                |
                | CLI parsing and dispatch     |
                +---------------+--------------+
                                |
          +---------------------+---------------------+
          |                     |                     |
   +------v------+       +------v------+       +------v------+
   | common.sh   |       | scan.sh     |       | duplicates  |
   | config/logs |       | disk/file   |       | size/hash   |
   | validation  |       | discovery   |       | grouping    |
   +------+------+       +------+------+       +------+------+
          |                     |                     |
          |              +------v------+       +------v------+
          +------------->| queue.sh    |------>| cleanup.sh  |
                         | flat-file   |       | preview and |
                         | review list |       | guarded run |
                         +-------------+       +------+------+
                                                     |
                                              +------v------+
                                              | report.sh   |
                                              | audit and   |
                                              | reports     |
                                              +-------------+
```

Describe the inputs and outputs of each module, the configuration process, how
records are represented, and how the modules communicate. Explain why flat
files are adequate for this lab's scope and what tradeoffs they introduce.

## 5. Operating-systems concepts

For each concept, identify where it appears in the design and how it will be
demonstrated:

| Concept | Planned demonstration |
| --- | --- |
| Processes and exit status | Bash starts GNU utilities and handles their results. |
| Filesystem metadata | File sizes and modification times inform scan results. |
| Paths and symbolic links | Canonical paths and target containment are checked before cleanup. |
| Permissions and privilege | Cleanup uses the invoking user's permissions; root execution is rejected by default. |
| Pipelines and streams | NUL-delimited paths and structured output support safe processing and piping. |
| Filesystem capacity | `df` and `du` provide filesystem and target-size snapshots. |
| File operations | Individual `rm` and empty-directory `rmdir` operations are guarded and reported. |

Add relevant course topics and explain how they connect to the implementation.

## 6. Threat and safety model

### Assets to protect

- System directories and user home data.
- Project source files and version-control metadata.
- User data outside the configured target roots.
- The integrity of queue, audit, and report records.

### Threats and failure cases

Consider accidental target misconfiguration, path traversal, symlinks escaping
the target, stale queue entries, project-root cleanup, malformed queue data,
permissions failures, and filesystem changes between preview and execution.

### Planned safeguards

- Refuse effective UID 0 unless the user explicitly passes `--allow-root`.
- Resolve cleanup paths canonically and require target-root containment.
- Block system paths, `$HOME`, configured protected paths, and project markers
  by default.
- Revalidate queue records and file metadata before removal.
- Do not recursively remove directories; use `rmdir` only for empty ones.
- Require the exact uppercase token `DELETE` on stdin for a real cleanup.
- Capture before/after metrics and per-item outcomes.

Document which risks remain, which safeguards are implemented, and how the
team will test each rejection path. Never claim that path checks eliminate all
concurrent filesystem races.

## 7. Testing and evaluation plan

Describe the test environment and how all tests avoid real user data. Include
synthetic fixtures for large and old files, temporary-name patterns, empty
directories, duplicate pairs, protected paths, and names containing spaces or
newlines.

| Test area | Example check | Expected result |
| --- | --- | --- |
| CLI and syntax | Help/version status; `bash -n` on scripts | Correct exit status; no syntax errors |
| Configuration | Valid and invalid paths, thresholds, and age values | Valid config accepted; invalid input rejected |
| Scanning | Large, stale, temporary, empty, and summary cases | Expected fixture paths and records are produced |
| Duplicates | Equal-content pair and exclusions | Duplicate group and reclaimable bytes are correct |
| Queue and preview | Add/list/remove and preview | Queue changes are visible; preview does not mutate targets |
| Safety | Protected path, project marker, escaping symlink | Candidate is rejected with a clear reason |
| Cleanup | Wrong token, dry-run, exact `DELETE` | Wrong token does not remove; dry-run is non-mutating; approved fixture removal is recorded |
| Reporting | Markdown/text output and history | Timestamped outputs and audit rows are generated |

State how results will be collected, how failures will be reproduced, and what
criteria determine that a test passed.

## 8. Milestones

| Milestone | Target date | Owner(s) | Deliverable / acceptance criteria |
| --- | --- | --- | --- |
| Requirements and design | | | Agreed scope, safety model, module layout |
| Configuration and CLI | | | Validated config, help, options, and command dispatch |
| Scanning and duplicate detection | | | Scans and duplicate fixtures pass |
| Queue and safety guards | | | Queue review and rejection cases pass |
| Cleanup and reporting | | | Confirmed cleanup, snapshots, audit, and reports work |
| Integration and final report | | | Full isolated test run and completed lab report |

Adjust milestones, dates, and ownership to match the lab schedule.

## 9. Team roles and responsibilities

Assign one primary owner and a reviewer for each area. Small teams may combine
roles, but record the division of work.

| Role | Name / student ID | Responsibilities | Reviewed by |
| --- | --- | --- | --- |
| Project coordination and integration | | Track requirements, interfaces, and integration | |
| Scanning and duplicate detection | | Implement discovery, metadata handling, and hashing | |
| Queue, cleanup, and safety | | Implement path guards, review flow, and cleanup reporting | |
| Testing and documentation | | Maintain isolated fixtures, test evidence, and lab documents | |

List any additional contributions and how the team will resolve design or
integration disagreements.

## 10. Risks and mitigations

| Risk | Likelihood / impact | Mitigation |
| --- | --- | --- |
| Incorrect target configuration | | Validate paths; review config; keep defaults conservative |
| Cleanup candidate changes after preview | | Revalidate immediately before each individual operation |
| Platform utility differences | | Target GNU/Linux and document GNU tool requirements |
| Test affects real data | | Run integration tests only against a trap-cleaned temporary fixture |
| Schedule or integration delay | | Agree on module interfaces early and integrate incrementally |

## 11. References

Add course-approved sources, GNU Bash and utility documentation, and any
additional references consulted. Follow the citation format required by the
course.
