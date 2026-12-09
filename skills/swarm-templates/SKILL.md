---
name: swarm-templates
description: Copy-paste formats for a rawrrness swarm - open questions in QUESTIONS.md, PROPOSAL sections, the result summary, builder and breaker task prompts, commit style, and readable-output rules.
---

# Swarm templates

There is no channel to interrupt your head mid-task: what you write down is
everything your head gets. Copy the formats below instead of inventing new ones.

## Open questions — /shared/QUESTIONS.md

Something you cannot decide? Write it down and point to it from RESULT.md.
Do not guess silently, and do not fail the whole task over it. One section per
question:

    ## <the question in one line>
    - Context: what you were doing and what you read
    - Options: what each implies
    - Leaning: what you would do if forced, and why
    - Blocks: yes/no — can you continue without the answer

## A better way — a PROPOSAL: section of RESULT.md

Found a shortcut or a better plan? Do not pivot silently: finish the assigned
work, then propose it. Your head rules; a discovered shortcut is an output, not
a detour.

    ## PROPOSAL: <title>
    - Problem with the current plan:
    - Proposal:
    - What breaks downstream:
    - Rough effort:

## The result summary — end of RESULT.md

One short paragraph, three things: what you did, the branch you pushed to your
outbox, and anything still open — including a pointer to your QUESTIONS.md
entry or a PROPOSAL section, if you wrote one.

## Builder and breaker pairs — for the head

When a result must be trustworthy, split it in two, sequentially: the breaker
needs the builder's output. A pair costs two slots; give different pairs
different parts of the project, so their biases cannot contaminate each other.

Builder task:

    Implement <part>. Self-verify with <the checks>. Push child/<name> and
    finish with the result summary. Change nothing outside <part>.

Breaker task — the same inputs, plus the builder's branch to read:

    Falsify the builder's result. Read its branch:
    git fetch /shared/<builder>/outbox.git child/<builder>:review/<builder>
    Your only goal is to break it: run it, probe the edges, check the claims.
    End RESULT.md with a verdict: holds, breaks-at: <where>, or
    inconclusive: <what>.

Then you adjudicate: merge what holds, record what broke and why.

## Commit style

Commit small — one logical change each — with messages that say why, and what
the change implies downstream.

## Keep the output readable

The point of a swarm is artifacts a human can re-derive:

- One STATUS/README is the single source of truth for current state; supersede
  it explicitly by date — never let it go stale silently.
- When a change ripples, note the impact: what else must change in the same
  batch.
- Evidence on claims; re-verify before merge.
