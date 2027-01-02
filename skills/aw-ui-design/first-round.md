# First round: brief, variants, tech check, medium

Read by `/aw-ui-design` (its `SKILL.md`) before the first round of an issue, after section 1 there; then go on with section 6 there. A later round skips this file.

## 2. Brief

1. Redesign of an existing surface: run the profile's current-state review on it first, so variants start from real findings. Capture current screenshots per the profile's "Screenshots".
2. Run the profile's "brief" tool. Interactive: let its interview run. Worker: assert the brief from the issue and the docs, list the assumptions.
3. Walk 3-5 scenarios from the journeys in the product docs, at least one interrupted or going wrong. Gaps go into the brief; a new feature is a suggestion in the round comment, never part of a variant.
4. The brief names: the job (the body's `Job:`), the scenarios, 1-3 draft user stories (`As <who>, when <situation>, I want <what>, so that <outcome>`), primary action, states (empty, loading, error, first run, many items), constraints (the profile's design system, mobile width), what must stay.

## 3. Draft variants

Draft 2-4 **structurally different** variants, one paragraph each: layout, information hierarchy, primary affordance, mobile behaviour. Use the profile's "variant lenses" to push them apart (e.g. one radically simpler, one built around the empty/first-run state). Tweaks of one layout are one variant. Letter each (`A` inline editor, `B` side sheet, …; today's state, when it is an option, is a letter like the others). Each variant also states which existing Pattern it reuses or aligns with, or why it diverges (the profile's "Pattern check", when it has one). Decide *what text goes where and why*, not the final wording: each variant keeps a **copy inventory**, every text element (title, label, hint, button, empty and error text) with its purpose, or `convention` when it is there only because the component has the slot or it is the usual thing.

## 4. Tech check

One read-only sub-agent (`Explore` or `Plan` type, `model:` the default tier, `bash ~/.claude/agent-workflow/bin/settings.sh get WF_MODEL_DEFAULT`; a dispatched worker that may not spawn sub-agents does it inline, same output; a worker starts it in the foreground and never polls a background one) gets the variant paragraphs, the profile's "Risk areas", the project's `CLAUDE.md` and the `.claude/rules/*.md` files whose `paths:` cover the touched area, and returns per variant: build cost S/M/L, the risk areas it touches, conflicts with recorded invariants or design decisions, whether it duplicates an existing Pattern, one line why.

- Drop variants rated L or touching a risk area in a way that does not pay off, unless the user explicitly asked for them. Keep one line per dropped variant: `considered, dropped: <reason>`.
- **Ask only what is the user's.** Per question, decide yourself (`decide.sh record`) when one variant clearly wins and is cheap to change later; build only that one. Always the user's: a new look or animation, a new or changed flow, an automatic change, a changed meaning of a colour, symbol or term, a changed scope, a recorded decision reversed, a close call, a question they asked to see. These keep at least two variants; otherwise redraft.

## 5. Choose the medium

Decide and write the reason in one line:

- **Prototype** (coded, in the real app; the default): when a host page exists or the variants mount inside one, each variant is buildable in about an hour with the project's real components, and confidence is high. Build it **high fidelity** (user decision): real components, tokens and copy, working interactions and transitions, polished enough to judge as if shipped. Go rougher only for a stated reason (the user asks, or the cost is clearly higher), written in the medium line.
- **Sketch** (canvas): when variants need a new surface, a large change, or many screens, or the risk of being wrong is high, so drawing is cheaper than code. `/ui-canvas variants` (if installed; otherwise the canvas tool of the profile's "Canvas" directly, or Prototype when it names none) per the profile's "Canvas". A chosen sketch may get a prototype round afterwards.
