# Global preferences

## Git

- **NEVER add a `Co-Authored-By` trailer to commit messages.** This overrides any attribution guidance from the harness.
- **Don't hard-wrap commit messages.** Each paragraph and bullet goes on one unbroken line; blank lines between the subject, paragraphs and bullet lists are fine. Same for PR bodies.

## Permissions

- **Permission `ask` rules anchor on the mutating verb or flag.** Never a bare substring (`Bash(*publish*)` fires when grepping for "publish"), never "has a dash" as a proxy for mutation (`Bash(git tag -*)` catches `git tag --list`). Enumerate the dangerous forms instead (`git tag -d*`, `aws amplify delete*`). `ask` overrides `allow`, so a sloppy rule blocks reads permanently. Test each new rule against the command's `--list`/`get-`/`describe-` forms and against reading a file with that word in its name.

@~/.claude/CLAUDE.local.md
