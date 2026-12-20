# CSE 210 Operating Systems Lab Report Outline

Replace prompts with the team's own implementation details and measured
results. Include only evidence collected from the actual test environment; do
not present example values as measured results.

## 1. Title page

- Project title: CleanSweep
- Course, lab section, instructor, and submission date
- Team members, student IDs, and contribution summary

## 2. Abstract

In one concise paragraph, describe the disk-visibility problem, the Bash/GNU
utility approach, the safety design, the test method, and the principal
measured results.

## 3. Introduction

### 3.1 Problem and motivation

Describe why users need visibility into large, stale, temporary, and duplicate
files and why cleanup should be reviewable rather than automatic.

### 3.2 Objectives and scope

List the requirements that were implemented and identify target environments,
supported operations, and excluded functionality.

### 3.3 Operating-systems learning goals

Connect the project to processes, filesystem metadata, permissions, path
resolution, storage capacity, and file operations.

## 4. Requirements and design

### 4.1 Functional and non-functional requirements

Summarize scanning, duplicate detection, queue management, preview, cleanup,
audit history, and reports. Include performance, portability, data-format, and
safety constraints.

### 4.2 Architecture

Include the final module diagram and describe responsibilities and data flow
among `cleansweep.sh`, the libraries, configuration, and runtime files.

### 4.3 Flat-file formats

Document the relevant schema and encoding for:

- `state/last_scan.tsv` and cleanup snapshots.
- `queues/pending.queue`.
- `logs/audit.log` and per-item cleanup results.
- Timestamped Markdown and text reports.

Explain how delimiters and filenames containing whitespace or newlines are
handled.

## 5. Implementation

### 5.1 Configuration and command-line interface

Explain defaults, overrides, validation, logging, and exit status behavior.

### 5.2 Disk visibility and duplicate detection

Describe filesystem/target summaries, large and stale file searches, empty
directory discovery, temporary-file matching, size-first duplicate grouping,
and hashing. State the hash algorithm used in the test environment.

### 5.3 Queue, safety guards, and cleanup

Explain queue review, canonical path checks, project and protected-path rules,
revalidation, confirmation, individual removal, and before/after snapshots.

### 5.4 Audit and reporting

Describe audit columns, history selection, report contents, and how cleanup
outcomes are associated with storage metrics.

### 5.5 Syscall and GNU coreutils mapping

CleanSweep is implemented in Bash and invokes user-space GNU utilities; it
does not issue raw syscalls directly. The table below maps visible project
operations to the commands used and the kinds of kernel interfaces those
commands generally need. Exact syscall sequences vary by utility version,
filesystem, and execution path. Treat these as conceptual mappings unless the
team measured them with an approved tracing tool.

| Project operation | GNU utility / shell feature | Filesystem or OS activity (conceptual) | Evidence / notes |
| --- | --- | --- | --- |
| Discover paths safely | GNU `find -print0` | Directory enumeration and metadata queries | |
| Read file size and modification time | GNU `stat` | Metadata lookup (commonly `stat`-family calls) | |
| Summarize target disk usage | GNU `du` | Directory traversal and metadata reads | |
| Read filesystem capacity | GNU `df` | Filesystem statistics query | |
| Resolve candidate paths | GNU `realpath` | Path-component traversal and metadata lookup | |
| Order scan records | GNU `sort` | Reads/writes streams; may use temporary files for large input | |
| Display human-readable sizes | GNU `numfmt` | User-space conversion of numeric values | |
| Verify file contents | GNU `sha256sum` (or `md5sum` fallback) | File reads through the normal I/O stack | |
| Remove a candidate file | GNU `rm` | Directory-entry removal (commonly `unlink`-family operation) | |
| Remove an empty directory | GNU `rmdir` | Empty directory removal (commonly `rmdir`-family operation) | |
| Persist queue, audit, and snapshots | Bash redirection plus GNU tools | File creation, append, rename, and writes | |

If tracing is part of the lab, identify the tool, command, environment, and
trace evidence separately. Do not equate a utility's name with a guaranteed
one-to-one syscall.

## 6. Threat and safety model

### 6.1 Assets and assumptions

List protected data, project files, system paths, audit records, and
assumptions about user permissions and configuration trust.

### 6.2 Threats and mitigations

| Threat / failure case | Mitigation implemented | Test or evidence |
| --- | --- | --- |
| Accidental privileged execution | Root guard; explicit override required | |
| System or configured protected path | Canonical path checks and protected-path list | |
| Candidate outside target or escaping symlink | Resolve canonical paths and enforce target containment | |
| Project-root source files | Block configured project markers by default | |
| Stale or modified queue candidate | Revalidate path and available metadata/hash before removal | |
| Accidental mass deletion | No recursive deletion; exact `DELETE` confirmation | |
| Concurrent filesystem change | Describe residual race and per-item revalidation | |

### 6.3 Residual risk

Explain why the safeguards reduce but cannot eliminate every race or
misconfiguration risk. Document any optional project-marker override and its
consequences.

## 7. Test environment, test cases, and results

### 7.1 Environment

Record GNU/Linux distribution and version, Bash version, GNU utility versions,
filesystem type if known, test date, and any relevant permissions. Do not
include secrets or unnecessary personal paths.

### 7.2 Test method

Describe the isolated temporary test root, synthetic fixture data, trap-based
cleanup, and how you confirmed the test did not operate on real user files.

### 7.3 Results

Fill in actual results. Include failures and fixes rather than reporting only
successful cases.

| ID | Test | Expected result | Actual result | Pass / fail | Evidence |
| --- | --- | --- | --- | --- | --- |
| T-01 | Help, version, and Bash syntax checks | Correct exit statuses; scripts parse | | | |
| T-02 | Config and validator edge cases | Valid values accepted; invalid values rejected | | | |
| T-03 | Large, old, temp, and empty-directory scans | Synthetic candidates are identified | | | |
| T-04 | Duplicate pair and exclusions | Matching contents grouped; exclusions honored | | | |
| T-05 | Queue add, list, remove, and deduplication | Queue reflects expected entries | | | |
| T-06 | Protected, project, and escaping-symlink paths | Unsafe paths are rejected with reasons | | | |
| T-07 | Preview and dry-run | No fixture files are removed | | | |
| T-08 | Wrong confirmation token | Cleanup aborts without deleting candidates | | | |
| T-09 | Exact `DELETE` confirmation | Only approved safe fixture items are removed and logged | | | |
| T-10 | Audit, history, and report formats | Records and requested report files are written | | | |

Summarize the pass/fail totals and explain any skipped or environment-dependent
tests.

## 8. Before-and-after evidence

Use the same target paths and measurement method before and after cleanup.
Include command context, timestamp, and units. Redact personal path details
where appropriate without hiding the relationship between measurements.

### 8.1 Storage metrics

| Target / filesystem | Metric | Before | After | Change | Command / source |
| --- | --- | ---: | ---: | ---: | --- |
| | `df` used bytes | | | | |
| | `df` available bytes | | | | |
| | `du` target bytes | | | | |
| | Queued reclaimable bytes | | | | |
| | Bytes reported deleted | | | | |

Explain differences between queued estimates, bytes processed, and observed
filesystem metrics. Filesystem allocation, concurrent activity, and metadata
may cause those values to differ.

### 8.2 Screenshots and command output

Insert before/after screenshots or terminal captures with captions:

- **Figure 1.** Target scan or filesystem summary before cleanup.
- **Figure 2.** Queue preview showing candidate counts, byte totals, and safety
  status before cleanup.
- **Figure 3.** Cleanup result and after-snapshot.
- **Figure 4.** Generated report or audit-history excerpt.

Screenshots are supplementary evidence; include readable tables or
machine-readable output excerpts for values used in the analysis.

### 8.3 Reclaimed items

| Item (redacted if needed) | Category | Size bytes | Result | Reason if skipped/failed |
| --- | --- | ---: | --- | --- |
| | | | | |

## 9. Analysis and discussion

Interpret the test outcomes and before/after measurements. Discuss correctness,
usability, safety behavior, runtime observations, and any differences between
the expected and observed results. Relate the implementation to the course
concepts identified above.

## 10. Limitations and future work

Discuss limitations demonstrated by the implementation and tests, including:

- GNU/Linux and GNU-utility assumptions; portability to other Unix-like systems
  is not guaranteed.
- Flat files are simple to inspect but do not provide database transactions or
  a general multi-process coordination mechanism.
- Hashing large candidates consumes I/O; MD5 fallback is weaker than SHA-256
  for collision resistance.
- Filesystem changes between validation and an operation cannot be eliminated
  entirely by path checks.
- `df`/`du` measurements may change due to allocation behavior or concurrent
  activity and are not guarantees of freed capacity.
- Cleanup is intentionally limited to individual files and empty directories;
  it does not recursively remove directory trees or recover deleted content.

Add only limitations that apply to the delivered version and support them
with evidence. Propose realistic future work separately from completed
functionality.

## 11. Conclusion

Summarize what was built, whether the stated objectives were met, the most
important test and measurement results, and what the team learned about
operating-system behavior.

## 12. References and appendices

Add course-approved references using the required citation style. Append
configuration examples, selected test output, audit/report excerpts, and
additional diagrams as needed.
