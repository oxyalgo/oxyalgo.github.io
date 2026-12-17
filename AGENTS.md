
## Ship (merge robot)
- Ship: push `agent/<topic>`; the merge robot ships it when checks pass (never push main yourself, never force-push).
- Result: `git fetch origin "+refs/merge-robot/*:refs/merge-robot/*"; git log -1 --format=%B refs/merge-robot/result/<topic>`.
- Undo: Actions -> Merge robot rollback -> Run.
<!-- merge robot proof 2026-12-17 -->
