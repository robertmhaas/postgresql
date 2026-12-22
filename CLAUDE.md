On this branch we're implementing a provenance system: for every function
the server calls, a record of the causal links that led to the call and the
role in control of each.  The long-term goal is to guard against attempts by
lower-privileged or differently-privileged accounts to abuse the privileges
of other users via indirect calls that the victim may not have anticipated.

Read these before changing or judging anything:

1. src/backend/nodes/README.provenance: what a chain contains and why.
   These are the rules.  If the code disagrees with it, one of them is wrong;
   find out which before going on.
2. src/include/nodes/provenance.h and src/backend/nodes/provenance.c: the
   data structures.

Known gaps in the implementation are marked with PROVENANCE-TODO comments.


Standards
=========

It's critical that no entries be omitted from a provenance chain.  We can
only stop Alice from doing bad things if we know that the code we're
executing came from Alice; if we erroneously believe it came from the
superuser, we won't understand that there's a possible issue.

A complete chain, back to the session, is always the preference.  An argument
that we should do anything else needs to show that it's both safe to do
otherwise and difficult to achieve a full chain.  Give both halves, in a
comment where the chain is cut short.  "The owner of the code is already
named" is not an argument: an entry can matter for dispelling confusion even
when it adds nothing to security.

Index 0 is the root of whatever Provenances you have been given.  Relying on
it is the easy, sloppy thing to do, and a major failure mode.  Before passing
0, ask what actually led to this call: a range table entry, a column, a
constraint, a catalog lookup you just made.  Pass 0 only when the object was
made for exactly this purpose and its root is the answer.

Provenance is passed explicitly, as a Provenances pointer and a
ProvenanceIndex, to avoid incorrectly relying on ambient authority.  Don't
add global or per-backend state that says "the current provenance".  The
number of signatures this changes is accepted.

A caller must say what led to a call.  Don't add a code path that accepts
NULL provenances and carries on, and don't pass NULL to get past one.

Any catalog lookup that influences which function is called, or with what
arguments, becomes part of the chain.  Don't do a catalog lookup only to
build a chain: record the owner where the lookup that made the decision
already happens.


Rulings and proposals
=====================

The rules in README.provenance come from the user's rulings.  Anything else
is a proposal, including every new name and every new mechanism, however
reasonable it seems.

- Don't file a case as "by design" on your own judgment.  If the right chain
  is a judgment call, raise it with the user as an open case, beginning with
  what the user is asked to decide, and say what the code does meanwhile.
- When the user rules, record it that day, in the user's words, and change
  README.provenance in the same commit as the code.
- Don't call an agent's choice a ruling, in a comment, a commit message or a
  note.
- Use the user's words for things.  Don't coin terms.

A commit that changes what any chain contains updates README.provenance and
the expected output of test_provenance in the same commit.


Checks
======

- src/test/modules/test_provenance prints the chain each function call gets.
  Run it after any change.
- contrib/pg_overexplain's 001_provenance prints every entry of a plan, so it
  is the test that sees an entry nothing uses.  Run it after a change to what
  the parser, rewriter or planner puts into a statement's provenances.
- After merging master, look for new callers of the entry points that take no
  chain (OidFunctionCallN, OidOutputFunctionCall and relatives): nothing
  reports them.


Coding Style Notes
==================

The developing pattern for top-level command entry points (ExecVacuum,
ExecRepack, ExecReindex, ExecuteTruncate, DefineRelation, etc.) is:

    /* Separate parse-time provenances from execution-time provenances. */
    provenances = InitProvenances(pstate->p_provenances, 0);

This creates a child Provenances that inherits the parse-time chain
but provides a separate object for execution-time entries. The result
is then threaded downward through the call stack. Callers further
down that need provenances receive the pointer as a parameter; they
generally should not copy that object again (either via InitProvenances
or copyObject) except where it makes sense to avoid polluting the
caller's provenances.

Use helper macros as effectively as possible e.g. don't
directly call InitProvenancesForCache when you could instead use
InitProvenancesForIndexExpressionCache, InitProvenancesForPartitionKeyCache,
etc.; don't directly call GetProvenance when you could use
ProvenanceForFunction, ProvenanceForConstraint, etc.

Some of the locutions pertaining to provenance construction are quite
lengthy. Overly long lines can easily result. Introduce intermediate
variables to avoid that where necessary. But also avoid introducing
line breaks or temporary variables without a good reason when we'd
fit in 78 characters or less without those things.
