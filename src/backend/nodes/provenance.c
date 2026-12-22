/*-------------------------------------------------------------------------
 *
 * provenance.c
 *	  Support code (mostly constructors) for provenances.
 *
 * See comments in src/include/nodes/provenance.h for overall goals.
 *
 * Portions Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * src/backend/nodes/provenance.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/htup_details.h"
#include "access/transam.h"
#include "catalog/namespace.h"
#include "catalog/objectaddress.h"
#include "catalog/pg_attrdef_d.h"
#include "catalog/pg_cast_d.h"
#include "catalog/pg_class.h"
#include "catalog/pg_constraint_d.h"
#include "catalog/pg_event_trigger_d.h"
#include "catalog/pg_foreign_data_wrapper_d.h"
#include "catalog/pg_foreign_server_d.h"
#include "catalog/pg_language_d.h"
#include "catalog/pg_opclass_d.h"
#include "catalog/pg_operator_d.h"
#include "catalog/pg_opfamily_d.h"
#include "catalog/pg_policy_d.h"
#include "catalog/pg_proc_d.h"
#include "catalog/pg_publication_d.h"
#include "catalog/pg_rewrite_d.h"
#include "catalog/pg_statistic_ext_d.h"
#include "catalog/pg_subscription_d.h"
#include "catalog/pg_transform_d.h"
#include "catalog/pg_trigger_d.h"
#include "catalog/pg_type_d.h"
#include "commands/defrem.h"
#include "miscadmin.h"
#include "nodes/nodeFuncs.h"
#include "nodes/provenance.h"
#include "port/pg_bitutils.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/syscache.h"

#define		INITIAL_NUM_PROVENANCE_ENTRIES		8

static ProvenanceIndex GetProvenanceInternal(Provenances *provenances,
											 ProvenanceKind kind,
											 Oid object_id, Oid role_id,
											 ProvenanceIndex parent_index);
static Oid	CombineSoleRoles(Oid sole_role_id1, Oid sole_role_id2);
static void UpdateSoleRoles(Provenances *provenances);
static ProvenanceIndex FindAppendedProvenances(Provenances *provenances,
											   Provenances *new_provenances,
											   ProvenanceIndex parent_index);
static char *DescribeRelationProvenance(ProvenanceKind kind, Oid object_id);
static char *DescribeObjectProvenance(ProvenanceKind kind, Oid object_id);
static bool OffsetProvenancesWalker(Node *node, ProvenanceIndex *offset);
static void OffsetProvenanceIndex(ProvenanceIndex *pidx,
								  ProvenanceIndex offset);

/*
 * A system provenance registered by a loadable module, with the shared
 * Provenances object whose root it is.
 */
typedef struct RegisteredProvenance
{
	char	   *name;
	ProvenanceEntry entry;
	Provenances provenances;
} RegisteredProvenance;

static RegisteredProvenance **registered_provenances = NULL;
static int	num_registered_provenances = 0;
static int	max_registered_provenances = 0;

/*
 * Shared Provenances objects whose root is a built-in system provenance,
 * indexed by kind.
 *
 * max_length is zero to mark these as read-only; see ProvenancesAreShared.
 */
#define SYSTEM_ENTRY(kind) \
	[kind] = { \
		.prov_kind = kind, \
		.prov_object_id = InvalidOid, \
		.prov_role_id = BOOTSTRAP_SUPERUSERID, \
		.prov_parent_index = 0, \
		.prov_sole_role_id = BOOTSTRAP_SUPERUSERID, \
	}
#define SYSTEM_PROVENANCES(kind) \
	[kind] = { \
		.type = T_Provenances, \
		.length = 1, \
		.max_length = 0, \
		.entries = &system_entries[kind], \
	}

static ProvenanceEntry system_entries[PROVENANCE_FIRST_REGISTERED] = {
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_ANALYZE),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_CATALOG),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_ENCODING_CONVERSION),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_EXECUTOR),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_EXTENSION_SCRIPT),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_FOREIGN_DATA_WRAPPER_HANDLER),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_INDEX_AM),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_INDEX_AM_HANDLER),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_PARSE_ANALYSIS),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_PARTITIONING),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_PLANNER),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_RI),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_SORT),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_SUBSCRIPTING_HANDLER),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_TABLESAMPLE_HANDLER),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_TABLE_AM_HANDLER),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_TEXT_SEARCH),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_TYPE_CACHE),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_TYPE_INPUT),
	SYSTEM_ENTRY(PROVENANCE_SYSTEM_TYPE_MODIFIER_OUTPUT),
};
static Provenances system_provenances[PROVENANCE_FIRST_REGISTERED] = {
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_ANALYZE),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_CATALOG),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_ENCODING_CONVERSION),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_EXECUTOR),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_EXTENSION_SCRIPT),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_FOREIGN_DATA_WRAPPER_HANDLER),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_INDEX_AM),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_INDEX_AM_HANDLER),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_PARSE_ANALYSIS),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_PARTITIONING),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_PLANNER),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_RI),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_SORT),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_SUBSCRIPTING_HANDLER),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_TABLESAMPLE_HANDLER),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_TABLE_AM_HANDLER),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_TEXT_SEARCH),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_TYPE_CACHE),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_TYPE_INPUT),
	SYSTEM_PROVENANCES(PROVENANCE_SYSTEM_TYPE_MODIFIER_OUTPUT),
};


/*
 * Initialize a Provenances object for use in bootstrap mode.
 */
Provenances *
InitProvenancesForBootstrap(void)
{
	Provenances *provenances = makeNode(Provenances);
	ProvenanceEntry *pentry;

	Assert(IsBootstrapProcessingMode());

	provenances->length = 1;
	provenances->max_length = INITIAL_NUM_PROVENANCE_ENTRIES;
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);

	pentry = &provenances->entries[0];
	pentry->prov_kind = PROVENANCE_SESSION;
	pentry->prov_object_id = InvalidOid;
	pentry->prov_role_id = BOOTSTRAP_SUPERUSERID;
	pentry->prov_parent_index = 0;
	pentry->prov_sole_role_id = pentry->prov_role_id;

	return provenances;
}

/*
 * Initialize a Provenances object with a root entry for the current session.
 *
 * This should ONLY be used for direct user inputs. If a Query (or something
 * else that has Provenance) originates anywhere other than from a direct
 * user input, it should use InitProvenances() to extend an existing Provenance
 * chain rather than creating an entirely new one.
 */
Provenances *
InitProvenancesForSession(void)
{
	Provenances *provenances = makeNode(Provenances);
	ProvenanceEntry *pentry;

	provenances->length = 1;
	provenances->max_length = INITIAL_NUM_PROVENANCE_ENTRIES;
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);

	pentry = &provenances->entries[0];
	pentry->prov_kind = PROVENANCE_SESSION;
	pentry->prov_object_id = InvalidOid;
	pentry->prov_role_id = GetSessionUserId();
	pentry->prov_parent_index = 0;
	pentry->prov_sole_role_id = pentry->prov_role_id;
	Assert(OidIsValid(pentry->prov_sole_role_id));

	return provenances;
}

/*
 * Initialize a Provenances object as a child of an existing one.
 *
 * The provenance chain from 'parent' beginning at 'parent_index' is copied
 * to the new object in such a way that it becomes the root provenance (i.e.
 * the chain from the existing object begins at index 0 in the new object).
 * Afterwards, new provenances can be added, extending that history.
 *
 * If the chain continues into the parent of 'parent', that part is copied
 * along with the rest, so the new object never has a parent of its own.
 */
Provenances *
InitProvenances(Provenances *parent, ProvenanceIndex parent_index)
{
	Provenances *provenances = makeNode(Provenances);
	ProvenanceIndex index = 0;

	provenances->length = 0;
	provenances->max_length = INITIAL_NUM_PROVENANCE_ENTRIES;
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);

	while (1)
	{
		ProvenanceEntry *pentry = &provenances->entries[index];
		ProvenanceEntry *parent_pentry = &parent->entries[parent_index];

		pentry->prov_kind = parent_pentry->prov_kind;
		pentry->prov_object_id = parent_pentry->prov_object_id;
		pentry->prov_role_id = parent_pentry->prov_role_id;
		pentry->prov_sole_role_id = ProvenanceSoleRole(parent, parent_index);

		if (!ProvenanceChainNext(&parent, &parent_index))
		{
			pentry->prov_parent_index = index;
			break;
		}

		pentry->prov_parent_index = ++index;

		if (index >= provenances->max_length)
		{
			int			new_max_length = provenances->max_length * 2;

			provenances->entries = repalloc_array(provenances->entries,
												  ProvenanceEntry,
												  new_max_length);
			provenances->max_length = new_max_length;
		}
	}

	provenances->length = index + 1;
	return provenances;
}

/*
 * Initialize a Provenances object as a child of an existing one, without
 * copying the existing chain.
 *
 * As with InitProvenances, index 0 of the new object stands for the chain
 * from 'parent' beginning at 'parent_index', and new provenances can be added
 * to extend it.  But only that one entry is copied; the rest of the chain is
 * reached through the new object's parent link, which points to 'parent'
 * itself or to its parent.  The new object must not outlive them.
 *
 * This is for function lookups made on account of some entry in 'parent',
 * when what they add does not belong in 'parent'.
 */
Provenances *
InitProvenancesNoCopy(Provenances *parent, ProvenanceIndex parent_index)
{
	Provenances *provenances = makeNode(Provenances);

	Assert(parent_index >= 0 && parent_index < parent->length);

	provenances->length = 1;
	provenances->max_length = INITIAL_NUM_PROVENANCE_ENTRIES;
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);
	provenances->entries[0] = parent->entries[parent_index];
	provenances->entries[0].prov_parent_index = 0;

	if (ProvenanceChainNext(&parent, &parent_index))
	{
		provenances->parent = parent;
		provenances->parent_index = parent_index;
	}

	return provenances;
}

/*
 * Initialize a Provenances object for a cache entry.
 *
 * Most of the time, a chain of Provenance should trace back all the way
 * to a user's session, but caches are a special case. For instance, we
 * don't want a relcache entry to have a provenance chain tracing back
 * to whatever query caused it to be created originally, because the cache
 * entry is independent of that original query. Instead, the catalog object
 * that gives rise to the cache becomes the root element of the corresponding
 * Provenances object.
 *
 * A function that is called while the cache entry is being built, as when
 * eval_const_expressions simplifies an index expression, is called because of
 * whatever led to the build.  The code that builds the entry sets the parent
 * link to that for the duration, and clears it before the entry is stored.
 */
Provenances *
InitProvenancesForCache(ProvenanceKind kind, Oid object_id, Oid role_id)
{
	Provenances *provenances = makeNode(Provenances);
	ProvenanceEntry *pentry;

	provenances->length = 1;
	provenances->max_length = INITIAL_NUM_PROVENANCE_ENTRIES;
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);

	pentry = &provenances->entries[0];
	pentry->prov_kind = kind;
	pentry->prov_object_id = object_id;
	pentry->prov_role_id = role_id;
	pentry->prov_parent_index = 0;
	pentry->prov_sole_role_id = pentry->prov_role_id;
	Assert(OidIsValid(pentry->prov_sole_role_id));

	return provenances;
}

/*
 * Initialize a Provenances object for one use of something that is kept and
 * used more than once, such as a saved plan.
 *
 * Every entry of 'cache_provenances' is copied to the new object at the same
 * index, so a tree that goes with 'cache_provenances' can be used with the
 * new object as it stands.  The new object's parent is a copy of the
 * provenance chain from 'parent' beginning at 'parent_index', which says what
 * led to this use.  Whatever parent 'cache_provenances' had, if any, belongs
 * to some other use and is not carried over.
 *
 * 'parent' can be NULL if what led to this use is not known.
 *
 * Compare AppendProvenances, which adds the cache's entries to an existing
 * object instead, so that the expression tree must be adjusted to match.
 */
Provenances *
InitProvenancesFromCache(Provenances *cache_provenances, Provenances *parent,
						 ProvenanceIndex parent_index)
{
	Provenances *provenances = makeNode(Provenances);

	provenances->length = cache_provenances->length;
	provenances->max_length =
		Max(pg_nextpower2_32(provenances->length),
			INITIAL_NUM_PROVENANCE_ENTRIES);
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);
	memcpy(provenances->entries, cache_provenances->entries,
		   provenances->length * sizeof(ProvenanceEntry));

	if (parent != NULL)
	{
		Assert(parent_index >= 0 && parent_index < parent->length);
		provenances->parent = InitProvenances(parent, parent_index);
		provenances->parent_index = 0;
	}

	return provenances;
}

/*
 * Initialize a Provenances object for what a function does during one call.
 *
 * The root is the function, and its provenance chain continues with whatever
 * led to the call, if the FmgrInfo says.  Anything that will be kept for
 * later calls needs provenances from InitProvenancesForCache instead, since
 * the next call may come from somewhere else.
 */
Provenances *
InitProvenancesForFunctionCall(FunctionCallInfo fcinfo)
{
	FmgrInfo   *flinfo = fcinfo->flinfo;
	Provenances *provenances;

	provenances = InitProvenancesForCache(PROVENANCE_FUNCTION,
										  flinfo->fn_oid, flinfo->fn_owner);
	if (flinfo->fn_provenances != NULL)
	{
		provenances->parent = InitProvenances(flinfo->fn_provenances,
											  flinfo->fn_pidx);
		provenances->parent_index = 0;
	}

	return provenances;
}

/*
 * Say what led to a use, during a function call, of something that a function
 * made during an earlier call and kept, such as a prepared plan.
 *
 * 'call_provenances' is for the current call, as made by
 * InitProvenancesForFunctionCall, and 'maker' is the function that made the
 * thing.  If that is the function now using it, what led to this use is
 * whatever led to the current call.  If not, the thing has been handed from
 * one function to another, and the function using it is part of how we got
 * here as well.
 */
void
ProvenanceParentForFunctionCall(Provenances *call_provenances, Oid maker,
								Provenances **parent,
								ProvenanceIndex *parent_index)
{
	ProvenanceEntry *pentry = &call_provenances->entries[0];

	if (OidIsValid(maker) && pentry->prov_kind == PROVENANCE_FUNCTION &&
		pentry->prov_object_id == maker)
	{
		*parent = call_provenances->parent;
		*parent_index = call_provenances->parent_index;
	}
	else
	{
		*parent = call_provenances;
		*parent_index = 0;
	}
}

/*
 * Initialize a Provenances object for a logical replication subscription.
 *
 * Like InitProvenancesForSession(), but for a logical replication worker
 * (on the subscriber side).
 */
Provenances *
InitProvenancesForSubscription(Oid suboid, Oid subowner)
{
	Provenances *provenances = makeNode(Provenances);
	ProvenanceEntry *pentry;

	provenances->length = 1;
	provenances->max_length = INITIAL_NUM_PROVENANCE_ENTRIES;
	provenances->entries = palloc_array(ProvenanceEntry,
										provenances->max_length);

	pentry = &provenances->entries[0];
	pentry->prov_kind = PROVENANCE_SUBSCRIPTION;
	pentry->prov_object_id = suboid;
	pentry->prov_role_id = subowner;
	pentry->prov_parent_index = 0;
	pentry->prov_sole_role_id = pentry->prov_role_id;
	Assert(OidIsValid(pentry->prov_sole_role_id));

	return provenances;
}

/*
 * Initialize a Provenances object whose root is the given system provenance.
 *
 * Unlike what GetSystemProvenances returns, this can be extended.
 */
Provenances *
InitProvenancesForSystem(ProvenanceKind kind)
{
	return InitProvenances(GetSystemProvenances(kind), 0);
}

/*
 * Initialize a Provenances object for a cache entry whose functions are
 * called on behalf of whichever function is using the entry at the time.
 *
 * The catalog object that gives rise to the entry is at *pidx, and its parent
 * is the root, which stands for the caller.  That is the given system
 * provenance, except while SetProvenancesCaller() has said who is calling.
 */
Provenances *
InitProvenancesForCacheWithCaller(ProvenanceKind system_kind,
								  ProvenanceKind kind, Oid object_id,
								  Oid role_id, ProvenanceIndex *pidx)
{
	Provenances *provenances = InitProvenancesForSystem(system_kind);

	*pidx = GetProvenance(provenances, kind, object_id, role_id, 0);

	return provenances;
}

/*
 * Make the function now being called, as 'fcinfo' describes, the caller in
 * provenances that InitProvenancesForCacheWithCaller made.
 *
 * The root becomes that function, and its chain continues with whatever led
 * to the function's own call.  That part is not copied, so
 * RestoreProvenancesCaller() must put back what we save in 'save' before the
 * function returns, even if it does so by throwing an error.
 *
 * If the function was not told what led to its call, the root becomes the
 * system provenance 'system_kind'.
 */
void
SetProvenancesCaller(Provenances *provenances, FunctionCallInfo fcinfo,
					 ProvenanceKind system_kind, ProvenancesCaller *save)
{
	FmgrInfo   *flinfo = fcinfo->flinfo;
	ProvenanceEntry *root = &provenances->entries[0];

	save->root = *root;
	save->parent = provenances->parent;
	save->parent_index = provenances->parent_index;

	if (flinfo == NULL || flinfo->fn_provenances == NULL)
	{
		*root = GetSystemProvenances(system_kind)->entries[0];
		provenances->parent = NULL;
		provenances->parent_index = 0;
	}
	else
	{
		Assert(OidIsValid(flinfo->fn_owner));
		root->prov_kind = PROVENANCE_FUNCTION;
		root->prov_object_id = flinfo->fn_oid;
		root->prov_role_id = flinfo->fn_owner;
		root->prov_sole_role_id = flinfo->fn_owner;
		provenances->parent = flinfo->fn_provenances;
		provenances->parent_index = flinfo->fn_pidx;
	}

	UpdateSoleRoles(provenances);
}

/*
 * Undo SetProvenancesCaller().
 */
void
RestoreProvenancesCaller(Provenances *provenances,
						 const ProvenancesCaller *save)
{
	provenances->entries[0] = save->root;
	provenances->parent = save->parent;
	provenances->parent_index = save->parent_index;

	UpdateSoleRoles(provenances);
}

/*
 * Get provenances, and the index within them, for the function of an operator
 * that trusted code found in an operator class or family, when there is no
 * chain to continue.  The chain is the operator, on top of the built-in
 * system provenance for the part of the system that is making the call.
 *
 * The object returned lasts as long as the backend, so that function lookup
 * data in a long-lived cache can point to it.
 */
Provenances *
ProvenancesForSystemOperator(ProvenanceKind kind, Oid opno, Oid oprowner,
							 ProvenanceIndex *pidx)
{
	static Provenances *provenances[PROVENANCE_FIRST_REGISTERED];

	Assert(kind >= 0 && kind < PROVENANCE_FIRST_REGISTERED);

	if (provenances[kind] == NULL)
	{
		MemoryContext oldcontext = MemoryContextSwitchTo(TopMemoryContext);

		provenances[kind] = InitProvenancesForSystem(kind);
		MemoryContextSwitchTo(oldcontext);
	}

	*pidx = ProvenanceForOperator(provenances[kind], opno, oprowner, 0);

	return provenances[kind];
}

/*
 * Get the shared Provenances object whose root is the given system provenance.
 *
 * Most chains trace back to a session, but where passing down the chain of
 * events that led to a call is not practical, we start the chain at a system
 * provenance instead, which names the part of the system that is making the
 * call. This is only for calls to functions that belong to the trusted
 * computing base: ones that the calling C code names itself, or finds in an
 * operator class or family. Where a chain is at hand, it should be used.
 *
 * The main case is a function called as a type input function: that happens
 * in so many places that the function is told only that it is being used as
 * a type input function, and anything it calls in turn gets a chain that
 * traces back to that. (The same function called as an ordinary SQL function
 * gets an ordinary chain.)
 *
 * The others are for a call that some part of the system makes for purposes
 * of its own, either because the call is not something that a query asked
 * for, as when the planner tries to prove that one clause implies another, or
 * because the function lookup data is kept somewhere that outlives any one
 * query, such as the type cache or the scan key for a system catalog.
 *
 * Any system provenance that a loadable module has registered can be a root.
 *
 * The result is read-only and must not be freed.
 */
Provenances *
GetSystemProvenances(ProvenanceKind kind)
{
	int			n = kind - PROVENANCE_FIRST_REGISTERED;

	if (kind >= 0 && kind < PROVENANCE_FIRST_REGISTERED &&
		system_provenances[kind].length > 0)
		return &system_provenances[kind];

	if (n >= 0 && n < num_registered_provenances)
		return &registered_provenances[n]->provenances;

	elog(ERROR, "provenance kind %d cannot be the root of a chain", kind);
}

/*
 * Register a system provenance on behalf of a loadable module.
 *
 * This is for code outside core that is part of the trusted computing base
 * in the same way that the planner is: a procedural language's handler, for
 * example.  'name' identifies the provenance and is also how it is described
 * to the user.  Registering the same name again returns the same kind, but
 * the number is only meaningful within this backend.
 */
ProvenanceKind
RegisterSystemProvenance(const char *name)
{
	RegisteredProvenance *registered;
	ProvenanceKind kind;

	if (name[0] == '\0')
		elog(ERROR, "system provenance name must not be empty");

	for (int i = 0; i < num_registered_provenances; i++)
	{
		if (strcmp(registered_provenances[i]->name, name) == 0)
			return PROVENANCE_FIRST_REGISTERED + i;
	}

	if (num_registered_provenances >= max_registered_provenances)
	{
		if (max_registered_provenances == 0)
		{
			max_registered_provenances = 8;
			registered_provenances =
				MemoryContextAlloc(TopMemoryContext,
								   max_registered_provenances *
								   sizeof(RegisteredProvenance *));
		}
		else
		{
			max_registered_provenances *= 2;
			registered_provenances =
				repalloc_array(registered_provenances,
							   RegisteredProvenance *,
							   max_registered_provenances);
		}
	}

	kind = PROVENANCE_FIRST_REGISTERED + num_registered_provenances;

	registered = MemoryContextAllocZero(TopMemoryContext,
										sizeof(RegisteredProvenance));
	registered->name = MemoryContextStrdup(TopMemoryContext, name);
	registered->entry.prov_kind = kind;
	registered->entry.prov_object_id = InvalidOid;
	registered->entry.prov_role_id = BOOTSTRAP_SUPERUSERID;
	registered->entry.prov_parent_index = 0;
	registered->entry.prov_sole_role_id = BOOTSTRAP_SUPERUSERID;
	registered->provenances.type = T_Provenances;
	registered->provenances.length = 1;
	registered->provenances.max_length = 0;
	registered->provenances.entries = &registered->entry;

	registered_provenances[num_registered_provenances++] = registered;

	return kind;
}

/*
 * Get the name under which a system provenance was registered.
 *
 * When a Provenances object is written out, a registered kind is identified
 * by this, since its number might mean something else to the reader.
 */
const char *
GetRegisteredProvenanceName(ProvenanceKind kind)
{
	int			n = kind - PROVENANCE_FIRST_REGISTERED;

	if (n < 0 || n >= num_registered_provenances)
		elog(ERROR, "unexpected provenance kind: %d", kind);

	return registered_provenances[n]->name;
}

/*
 * Create a new provenance history by extending an existing one with a new
 * entry.
 *
 * This function automatically deduplicates: if an identical entry with the
 * same parent already exists, it will return the entry of the existing index.
 * Otherwise, it will add a new entry pointing to the specified parent and
 * return the new index.
 */
ProvenanceIndex
GetProvenance(Provenances *provenances, ProvenanceKind kind, Oid object_id,
			  Oid role_id, ProvenanceIndex parent_index)
{
	ProvenanceEntry *pentry;
	int			length = provenances->length;
	ProvenanceIndex index;
	Oid			parent_sole_role_id;

	Assert(kind != PROVENANCE_SESSION);
	Assert(kind != PROVENANCE_SYSTEM_TYPE_INPUT);

	index = GetProvenanceInternal(provenances, kind, object_id, role_id,
								  parent_index);
	if (provenances->length == length)
		return index;

	pentry = &provenances->entries[index];
	parent_sole_role_id = provenances->entries[parent_index].prov_sole_role_id;

	if (role_id == BOOTSTRAP_SUPERUSERID)
		pentry->prov_sole_role_id = parent_sole_role_id;
	else if (parent_sole_role_id == BOOTSTRAP_SUPERUSERID ||
			 parent_sole_role_id == role_id)
		pentry->prov_sole_role_id = role_id;
	else
		pentry->prov_sole_role_id = InvalidOid;

	return index;
}

/*
 * Remove the entry at the given index, which must be the last one.
 *
 * This is for a caller that had to add an entry before it could know whether
 * anything would refer to it, and has found that nothing does.
 */
void
RemoveLastProvenance(Provenances *provenances, ProvenanceIndex index)
{
	Assert(!ProvenancesAreShared(provenances));
	Assert(index > 0 && index == provenances->length - 1);

	provenances->length--;
}

/*
 * Internal workhorse for GetProvenance.
 *
 * This function handles deduplication and the initialization of a new entry,
 * if we create one, except that it does not initialize the new entry's
 * prov_sole_role_id. That is left to the caller.
 */
static ProvenanceIndex
GetProvenanceInternal(Provenances *provenances, ProvenanceKind kind,
					  Oid object_id, Oid role_id,
					  ProvenanceIndex parent_index)
{
	ProvenanceEntry *pentry;
	ProvenanceIndex i;

	Assert(!ProvenancesAreShared(provenances));
	Assert(parent_index >= 0);
	Assert(parent_index < provenances->length);

	for (i = 0; i < provenances->length; ++i)
	{
		pentry = &provenances->entries[i];

		if (pentry->prov_kind == kind &&
			pentry->prov_object_id == object_id &&
			pentry->prov_role_id == role_id &&
			pentry->prov_parent_index == parent_index)
			return i;
	}

	if (provenances->length >= provenances->max_length)
	{
		int			new_max_length = provenances->max_length * 2;

		provenances->entries = repalloc_array(provenances->entries,
											  ProvenanceEntry,
											  new_max_length);
		provenances->max_length = new_max_length;
	}

	i = provenances->length++;
	pentry = &provenances->entries[i];
	pentry->prov_kind = kind;
	pentry->prov_object_id = object_id;
	pentry->prov_role_id = role_id;
	pentry->prov_parent_index = parent_index;

	return i;
}

/*
 * As GetProvenance, but handling the special case for casts.
 *
 * For a cast, we can't set the prov_role_id of the new entry to anything
 * but InvalidOid, because a cast has no recorded owner.
 *
 * However, we can still set prov_sole_role_id, because in effect the
 * ownership of the cast is shared between the owners of the source and
 * target types.
 */
ProvenanceIndex
ProvenanceForCast(Provenances *provenances, Oid object_id, Oid source_owner,
				  Oid target_owner, ProvenanceIndex parent_index)
{
	int			length = provenances->length;
	ProvenanceIndex index;
	Oid			sole_role_id;

	index = GetProvenanceInternal(provenances, PROVENANCE_CAST, object_id,
								  InvalidOid, parent_index);

	if (provenances->length == length)
		return index;

	sole_role_id = provenances->entries[parent_index].prov_sole_role_id;

	if (source_owner != BOOTSTRAP_SUPERUSERID)
	{
		if (sole_role_id == BOOTSTRAP_SUPERUSERID ||
			sole_role_id == source_owner)
			sole_role_id = source_owner;
		else
			sole_role_id = InvalidOid;
	}

	if (target_owner != BOOTSTRAP_SUPERUSERID)
	{
		if (sole_role_id == BOOTSTRAP_SUPERUSERID ||
			sole_role_id == target_owner)
			sole_role_id = target_owner;
		else
			sole_role_id = InvalidOid;
	}

	provenances->entries[index].prov_sole_role_id = sole_role_id;

	return index;
}

/*
 * Advance to the next link of a provenance chain, which may be in the parent
 * of the given Provenances object.
 *
 * Returns false, and changes nothing, if the given entry ends the chain.
 */
bool
ProvenanceChainNext(Provenances **provenances, ProvenanceIndex *pidx)
{
	Provenances *current = *provenances;
	ProvenanceEntry *pentry = &current->entries[*pidx];

	Assert(IsA(current, Provenances));
	Assert(*pidx >= 0 && *pidx < current->length);

	if (pentry->prov_parent_index != *pidx)
	{
		*pidx = pentry->prov_parent_index;
		return true;
	}

	if (current->parent == NULL)
		return false;

	*provenances = current->parent;
	*pidx = current->parent_index;
	return true;
}

/*
 * Get the entry at which a provenance chain ends.
 */
ProvenanceEntry *
ProvenanceChainEnd(Provenances *provenances, ProvenanceIndex pidx)
{
	while (ProvenanceChainNext(&provenances, &pidx))
		;

	return &provenances->entries[pidx];
}

/*
 * Is this a kind of provenance at which a chain can properly end: a session,
 * a subscription or a system provenance?
 *
 * A chain that ends anywhere else, such as at a function, was made for
 * something that is kept and used more than once, and whoever is using it
 * has not said what led to that use.  See InitProvenancesFromCache.
 */
bool
ProvenanceKindCanEndChain(ProvenanceKind kind)
{
	if (kind == PROVENANCE_SESSION || kind == PROVENANCE_SUBSCRIPTION)
		return true;
	if (kind >= PROVENANCE_FIRST_REGISTERED)
		return true;

	return system_provenances[kind].length > 0;
}

/*
 * Are two provenance chains the same, entry for entry?
 *
 * How the entries are divided between each Provenances object and its parent
 * makes no difference.
 */
bool
ProvenanceChainsEqual(Provenances *provenances1, ProvenanceIndex pidx1,
					  Provenances *provenances2, ProvenanceIndex pidx2)
{
	/* This also covers the owners of the types of any casts. */
	if (ProvenanceSoleRole(provenances1, pidx1) !=
		ProvenanceSoleRole(provenances2, pidx2))
		return false;

	for (;;)
	{
		ProvenanceEntry *pentry1 = &provenances1->entries[pidx1];
		ProvenanceEntry *pentry2 = &provenances2->entries[pidx2];
		bool		more1;
		bool		more2;

		if (pentry1->prov_kind != pentry2->prov_kind ||
			pentry1->prov_object_id != pentry2->prov_object_id ||
			pentry1->prov_role_id != pentry2->prov_role_id)
			return false;

		more1 = ProvenanceChainNext(&provenances1, &pidx1);
		more2 = ProvenanceChainNext(&provenances2, &pidx2);
		if (!more1 || !more2)
			return more1 == more2;
	}
}

/*
 * Get the sole role of a whole provenance chain.
 *
 * This is as described for prov_sole_role_id, except that it also covers
 * the part of the chain that lies in the parent of the Provenances object.
 */
Oid
ProvenanceSoleRole(Provenances *provenances, ProvenanceIndex pidx)
{
	ProvenanceEntry *pentry = &provenances->entries[pidx];
	Oid			sole_role_id = pentry->prov_sole_role_id;

	while (provenances->parent != NULL)
	{
		pentry = &provenances->parent->entries[provenances->parent_index];
		provenances = provenances->parent;
		sole_role_id = CombineSoleRoles(sole_role_id,
										pentry->prov_sole_role_id);
	}

	return sole_role_id;
}

/*
 * Get the sole role of a chain made by joining two chains.
 */
static Oid
CombineSoleRoles(Oid sole_role_id1, Oid sole_role_id2)
{
	if (sole_role_id1 == sole_role_id2 ||
		sole_role_id2 == BOOTSTRAP_SUPERUSERID)
		return sole_role_id1;
	if (sole_role_id1 == BOOTSTRAP_SUPERUSERID)
		return sole_role_id2;

	return InvalidOid;
}

/*
 * Set prov_sole_role_id anew in every entry but the root, after the root has
 * changed.
 */
static void
UpdateSoleRoles(Provenances *provenances)
{
	for (int i = 1; i < provenances->length; i++)
	{
		ProvenanceEntry *pentry = &provenances->entries[i];
		ProvenanceEntry *parent;

		Assert(pentry->prov_parent_index < i);
		parent = &provenances->entries[pentry->prov_parent_index];
		pentry->prov_sole_role_id =
			CombineSoleRoles(parent->prov_sole_role_id,
							 pentry->prov_role_id);
	}
}

/*
 * Get the provenance index for a call to the function that implements an
 * operator.
 *
 * 'pidx' says why the operator's expression node is there.  The function is
 * called because of the operator, so its chain is that one extended by the
 * operator itself.
 */
ProvenanceIndex
ProvenanceForOperatorFunction(Provenances *provenances, Oid opno,
							  Oid oprowner, ProvenanceIndex pidx)
{
	/*
	 * PROVENANCE-TODO: None of these should happen.  For now, leave the index
	 * alone and let fmgr_info report the first two.
	 */
	if (provenances == NULL || pidx < 0 || pidx >= provenances->length)
		return pidx;
	if (!OidIsValid(oprowner))
	{
		elog(DEBUG1, "operator %u has no owner on its expression node", opno);
		return pidx;
	}

	return ProvenanceForOperator(provenances, opno, oprowner, pidx);
}

/*
 * Get the provenance index for a call to a function that some part of the
 * system found in an operator class or family on account of an expression
 * node.
 *
 * 'pidx' says why the node is there, or why its operator is used if the
 * lookup started from one.  The chain is that one extended by the system
 * provenance 'kind', which says what part of the system did the lookup.
 */
ProvenanceIndex
ProvenanceForSystem(Provenances *provenances, ProvenanceKind kind,
					ProvenanceIndex pidx)
{
	/* PROVENANCE-TODO: as in ProvenanceForOperatorFunction */
	if (provenances == NULL || pidx < 0 || pidx >= provenances->length)
		return pidx;

	return GetProvenance(provenances, kind, InvalidOid,
						 BOOTSTRAP_SUPERUSERID, pidx);
}

/*
 * Get the provenance index for a call to a function of the transform for the
 * given type and language.
 *
 * 'pidx' says why the value is being converted.  A transform has no owner.
 * Only the type's owner can create one, so that is the role we name.
 */
ProvenanceIndex
ProvenanceForTransformFunction(Provenances *provenances, Oid typid,
							   Oid langid, ProvenanceIndex pidx)
{
	Oid			transformid = get_transform_oid(typid, langid, false);

	return ProvenanceForTransform(provenances, transformid,
								  get_typowner(typid), pidx);
}

/*
 * Get the provenance index for values read from a relation's column.
 *
 * Such a value has its type because the relation declares it.  With no
 * relation, the result is 'pidx'.
 */
ProvenanceIndex
ProvenanceForRelationColumn(Provenances *provenances, Oid relid,
							ProvenanceIndex pidx)
{
	Oid			owner;

	if (provenances == NULL || !OidIsValid(relid))
		return pidx;

	owner = get_rel_owner(relid);
	if (!OidIsValid(owner))
		return pidx;

	return ProvenanceForColumn(provenances, relid, owner, pidx);
}

/*
 * Get the provenance index for a call to a type's output function.
 *
 * 'pidx' says why the value is being converted.  The function is called
 * because the type names it, so its chain is that one extended by the type,
 * unless that chain already ends with the type.
 */
ProvenanceIndex
ProvenanceForTypeIOFunction(Provenances *provenances, Oid typid,
							Oid typowner, ProvenanceIndex pidx)
{
	ProvenanceEntry *pentry;

	/*
	 * PROVENANCE-TODO: None of these should happen.  For now, leave the index
	 * alone and let fmgr_info report it.
	 */
	if (provenances == NULL || pidx < 0 || pidx >= provenances->length)
		return pidx;

	pentry = &provenances->entries[pidx];
	if (pentry->prov_kind == PROVENANCE_TYPE &&
		pentry->prov_object_id == typid && pentry->prov_role_id == typowner)
		return pidx;

	return ProvenanceForType(provenances, typid, typowner, pidx);
}

/*
 * Graft one provenance chain onto the end of another.
 *
 * new_provenances is the chain to be grafted, and all of its entries are
 * added into provenances, with the provenances chain rooted at parent_index
 * as the parent of all chains represented in new_provenance.
 *
 * This typically happens when new_provenances was initialized using
 * InitProvenancesForCache(), and the expression tree stored in the cache
 * is being used for something that has a provenance history of its own.
 * In general, the cached expression tree is independent of the calling
 * context, but when used in a certain context, the provenance chain is
 * the sequence of entries that led to its use plus the sequence of entries
 * from the cache's own provenance.
 *
 * As GetProvenance does for a single entry, this deduplicates: if the same
 * entries have already been grafted at the same place, as when one policy's
 * quals are used twice in a query, the offset of the existing copy is
 * returned and nothing is added.
 */
ProvenanceIndex
AppendProvenances(Provenances *provenances, Provenances *new_provenances,
				  ProvenanceIndex parent_index)
{
	int			total_length = provenances->length + new_provenances->length;
	ProvenanceIndex offset;
	Oid			parent_sole_role_id;

	Assert(!ProvenancesAreShared(provenances));
	Assert(new_provenances->parent == NULL);
	Assert(parent_index >= 0 && parent_index < provenances->length);

	offset = FindAppendedProvenances(provenances, new_provenances,
									 parent_index);
	if (offset >= 0)
		return offset;
	offset = provenances->length;

	if (total_length > provenances->max_length)
	{
		int			new_max_length = pg_nextpower2_32(total_length);

		provenances->entries = repalloc_array(provenances->entries,
											  ProvenanceEntry,
											  new_max_length);
		provenances->max_length = new_max_length;
	}

	parent_sole_role_id = provenances->entries[parent_index].prov_sole_role_id;

	for (int i = 0; i < new_provenances->length; ++i)
	{
		ProvenanceEntry *new_pentry = &new_provenances->entries[i];
		ProvenanceEntry *pentry = &provenances->entries[i + offset];

		pentry->prov_kind = new_pentry->prov_kind;
		pentry->prov_object_id = new_pentry->prov_object_id;
		pentry->prov_role_id = new_pentry->prov_role_id;

		if (i == 0)
			pentry->prov_parent_index = parent_index;
		else
			pentry->prov_parent_index = new_pentry->prov_parent_index + offset;

		if (parent_sole_role_id == new_pentry->prov_sole_role_id)
			pentry->prov_sole_role_id = new_pentry->prov_sole_role_id;
		else if (parent_sole_role_id == BOOTSTRAP_SUPERUSERID)
			pentry->prov_sole_role_id = new_pentry->prov_sole_role_id;
		else if (new_pentry->prov_sole_role_id == BOOTSTRAP_SUPERUSERID)
			pentry->prov_sole_role_id = parent_sole_role_id;
		else
			pentry->prov_sole_role_id = InvalidOid;
	}

	provenances->length += new_provenances->length;
	return offset;
}

/*
 * Find where AppendProvenances has already grafted 'new_provenances' onto the
 * chain at 'parent_index', or return -1 if it has not.
 *
 * The search starts after the root, since an entry grafted at the root is a
 * child of it and never the root itself.
 */
static ProvenanceIndex
FindAppendedProvenances(Provenances *provenances,
						Provenances *new_provenances,
						ProvenanceIndex parent_index)
{
	int			new_length = new_provenances->length;

	for (ProvenanceIndex offset = 1;
		 offset + new_length <= provenances->length;
		 offset++)
	{
		int			i;

		for (i = 0; i < new_length; i++)
		{
			ProvenanceEntry *new_pentry = &new_provenances->entries[i];
			ProvenanceEntry *pentry = &provenances->entries[offset + i];
			ProvenanceIndex expected_parent;

			if (i == 0)
				expected_parent = parent_index;
			else
				expected_parent = new_pentry->prov_parent_index + offset;

			if (pentry->prov_kind != new_pentry->prov_kind ||
				pentry->prov_object_id != new_pentry->prov_object_id ||
				pentry->prov_role_id != new_pentry->prov_role_id ||
				pentry->prov_parent_index != expected_parent)
				break;
		}

		if (i == new_length)
			return offset;
	}

	return -1;
}

/*
 * Describe a single provenance.
 *
 * If the object no longer exists, we describe it by OID rather than failing;
 * this is because we expect to use this while constructing error messages,
 * and a failure here would would result in the user seeign a much less
 * useful diagnostic.
 */
char *
DescribeProvenance(ProvenanceKind kind, Oid object_id)
{
	if (kind >= PROVENANCE_FIRST_REGISTERED)
		return pstrdup(GetRegisteredProvenanceName(kind));

	switch ((BuiltinProvenanceKind) kind)
	{
		case PROVENANCE_SESSION:
			return pstrdup(_("session"));
		case PROVENANCE_SYSTEM_ANALYZE:
			return pstrdup(_("ANALYZE"));
		case PROVENANCE_SYSTEM_CATALOG:
			return pstrdup(_("system catalog access"));
		case PROVENANCE_SYSTEM_ENCODING_CONVERSION:
			return pstrdup(_("encoding conversion"));
		case PROVENANCE_SYSTEM_EXECUTOR:
			return pstrdup(_("executor"));
		case PROVENANCE_SYSTEM_EXTENSION_SCRIPT:
			return pstrdup(_("extension script"));
		case PROVENANCE_SYSTEM_FOREIGN_DATA_WRAPPER_HANDLER:
			return pstrdup(_("foreign-data wrapper handler"));
		case PROVENANCE_SYSTEM_INDEX_AM:
			return pstrdup(_("index access method"));
		case PROVENANCE_SYSTEM_INDEX_AM_HANDLER:
			return pstrdup(_("index access method handler"));
		case PROVENANCE_SYSTEM_PARSE_ANALYSIS:
			return pstrdup(_("parse analysis"));
		case PROVENANCE_SYSTEM_PARTITIONING:
			return pstrdup(_("partitioning"));
		case PROVENANCE_SYSTEM_PLANNER:
			return pstrdup(_("planner"));
		case PROVENANCE_SYSTEM_RI:
			return pstrdup(_("referential integrity check"));
		case PROVENANCE_SYSTEM_SORT:
			return pstrdup(_("sort"));
		case PROVENANCE_SYSTEM_SUBSCRIPTING_HANDLER:
			return pstrdup(_("subscripting handler"));
		case PROVENANCE_SYSTEM_TABLESAMPLE_HANDLER:
			return pstrdup(_("tablesample method handler"));
		case PROVENANCE_SYSTEM_TABLE_AM_HANDLER:
			return pstrdup(_("table access method handler"));
		case PROVENANCE_SYSTEM_TEXT_SEARCH:
			return pstrdup(_("text search"));
		case PROVENANCE_SYSTEM_TYPE_CACHE:
			return pstrdup(_("type cache"));
		case PROVENANCE_SYSTEM_TYPE_INPUT:
			return pstrdup(_("type input function"));
		case PROVENANCE_SYSTEM_TYPE_MODIFIER_OUTPUT:
			return pstrdup(_("type modifier output function"));

		case PROVENANCE_COLUMN:
		case PROVENANCE_FOREIGN_TABLE:
		case PROVENANCE_INDEX_DEFINITION:
		case PROVENANCE_INDEX_EXPRESSION:
		case PROVENANCE_INDEX_PREDICATE:
		case PROVENANCE_INHERITANCE_PARENT:
		case PROVENANCE_MATERIALIZED_VIEW:
		case PROVENANCE_PARTITION_BOUND:
		case PROVENANCE_PARTITION_KEY:
			return DescribeRelationProvenance(kind, object_id);

		case PROVENANCE_ATTRDEFAULT:
		case PROVENANCE_CAST:
		case PROVENANCE_CONSTRAINT:
		case PROVENANCE_EVENT_TRIGGER:
		case PROVENANCE_FOREIGN_DATA_WRAPPER:
		case PROVENANCE_FOREIGN_SERVER:
		case PROVENANCE_FUNCTION:
		case PROVENANCE_LANGUAGE:
		case PROVENANCE_OPCLASS:
		case PROVENANCE_OPERATOR:
		case PROVENANCE_OPFAMILY:
		case PROVENANCE_POLICY:
		case PROVENANCE_PUBLICATION:
		case PROVENANCE_RULE:
		case PROVENANCE_STATISTICS:
		case PROVENANCE_SUBSCRIPTION:
		case PROVENANCE_TRANSFORM:
		case PROVENANCE_TRIGGER:
		case PROVENANCE_TYPE:
			return DescribeObjectProvenance(kind, object_id);

		case PROVENANCE_FIRST_REGISTERED:
			break;
	}

	elog(ERROR, "unexpected provenance kind: %d", (int) kind);
}

/*
 * Describe a relation provenance.
 *
 * We don't use getObjectDescription in these cases, because we want to
 * substitute our own description strings.
 */
static char *
DescribeRelationProvenance(ProvenanceKind kind, Oid object_id)
{
	HeapTuple	relTup;
	Form_pg_class relForm;
	char	   *nspname;
	char	   *relname;

	relTup = SearchSysCache1(RELOID, ObjectIdGetDatum(object_id));
	if (!HeapTupleIsValid(relTup))
	{
		switch (kind)
		{
			case PROVENANCE_COLUMN:
				return psprintf(_("column property of relation with OID %u"),
								object_id);
			case PROVENANCE_FOREIGN_TABLE:
				return psprintf(_("foreign table with OID %u"),
								object_id);
			case PROVENANCE_INDEX_DEFINITION:
				return psprintf(_("index with OID %u"),
								object_id);
			case PROVENANCE_INDEX_EXPRESSION:
				return psprintf(_("index expressions on relation with OID %u"),
								object_id);
			case PROVENANCE_INDEX_PREDICATE:
				return psprintf(_("index predicate of relation with OID %u"),
								object_id);
			case PROVENANCE_INHERITANCE_PARENT:
				return psprintf(_("parent table with OID %u"),
								object_id);
			case PROVENANCE_MATERIALIZED_VIEW:
				return psprintf(_("materialized view with OID %u"),
								object_id);
			case PROVENANCE_PARTITION_BOUND:
				return psprintf(_("partition bound of relation with OID %u"),
								object_id);
			case PROVENANCE_PARTITION_KEY:
				return psprintf(_("partition key of relation with OID %u"),
								object_id);
			default:
				elog(ERROR, "unexpected provenance kind: %d",
					 (int) kind);
		}
	}

	relForm = (Form_pg_class) GETSTRUCT(relTup);

	/* Qualify the name if not visible in search path. */
	if (RelationIsVisible(object_id))
		nspname = NULL;
	else
		nspname = get_namespace_name(relForm->relnamespace);

	relname = quote_qualified_identifier(nspname,
										 NameStr(relForm->relname));

	ReleaseSysCache(relTup);

	switch (kind)
	{
		case PROVENANCE_COLUMN:
			return psprintf(_("column property of %s"), relname);
		case PROVENANCE_FOREIGN_TABLE:
			return psprintf(_("foreign table %s"), relname);
		case PROVENANCE_INDEX_DEFINITION:
			return psprintf(_("index %s"), relname);
		case PROVENANCE_INDEX_EXPRESSION:
			return psprintf(_("index expressions on %s"), relname);
		case PROVENANCE_INDEX_PREDICATE:
			return psprintf(_("index predicate of %s"), relname);
		case PROVENANCE_INHERITANCE_PARENT:
			return psprintf(_("parent table %s"), relname);
		case PROVENANCE_MATERIALIZED_VIEW:
			return psprintf(_("materialized view %s"), relname);
		case PROVENANCE_PARTITION_BOUND:
			return psprintf(_("partition bound of %s"), relname);
		case PROVENANCE_PARTITION_KEY:
			return psprintf(_("partition key of %s"), relname);
		default:
			elog(ERROR, "unexpected provenance kind: %d",
				 (int) kind);
	}
}

/*
 * Describe a non-relation catalog-backed provenance entry.
 *
 * getObjectDescription() can do most of the work for us, but we need to
 * handle the case where the object no longer exists.
 */
static char *
DescribeObjectProvenance(ProvenanceKind kind, Oid object_id)
{
	ObjectAddress addr;
	Oid			class_id;
	char	   *result;

	switch (kind)
	{
		case PROVENANCE_ATTRDEFAULT:
			class_id = AttrDefaultRelationId;
			break;
		case PROVENANCE_CAST:
			class_id = CastRelationId;
			break;
		case PROVENANCE_CONSTRAINT:
			class_id = ConstraintRelationId;
			break;
		case PROVENANCE_EVENT_TRIGGER:
			class_id = EventTriggerRelationId;
			break;
		case PROVENANCE_FOREIGN_DATA_WRAPPER:
			class_id = ForeignDataWrapperRelationId;
			break;
		case PROVENANCE_FOREIGN_SERVER:
			class_id = ForeignServerRelationId;
			break;
		case PROVENANCE_FUNCTION:
			class_id = ProcedureRelationId;
			break;
		case PROVENANCE_LANGUAGE:
			class_id = LanguageRelationId;
			break;
		case PROVENANCE_OPCLASS:
			class_id = OperatorClassRelationId;
			break;
		case PROVENANCE_OPERATOR:
			class_id = OperatorRelationId;
			break;
		case PROVENANCE_OPFAMILY:
			class_id = OperatorFamilyRelationId;
			break;
		case PROVENANCE_POLICY:
			class_id = PolicyRelationId;
			break;
		case PROVENANCE_PUBLICATION:
			class_id = PublicationRelationId;
			break;
		case PROVENANCE_RULE:
			class_id = RewriteRelationId;
			break;
		case PROVENANCE_STATISTICS:
			class_id = StatisticExtRelationId;
			break;
		case PROVENANCE_SUBSCRIPTION:
			class_id = SubscriptionRelationId;
			break;
		case PROVENANCE_TRANSFORM:
			class_id = TransformRelationId;
			break;
		case PROVENANCE_TRIGGER:
			class_id = TriggerRelationId;
			break;
		case PROVENANCE_TYPE:
			class_id = TypeRelationId;
			break;
		default:
			elog(ERROR, "unexpected provenance kind: %d",
				 (int) kind);
	}

	ObjectAddressSet(addr, class_id, object_id);
	result = getObjectDescription(&addr, true);
	if (result != NULL)
		return result;

	switch (kind)
	{
		case PROVENANCE_ATTRDEFAULT:
			return psprintf(_("attribute default with OID %u"),
							object_id);
		case PROVENANCE_CAST:
			return psprintf(_("cast with OID %u"), object_id);
		case PROVENANCE_CONSTRAINT:
			return psprintf(_("constraint with OID %u"),
							object_id);
		case PROVENANCE_EVENT_TRIGGER:
			return psprintf(_("event trigger with OID %u"),
							object_id);
		case PROVENANCE_FOREIGN_DATA_WRAPPER:
			return psprintf(_("foreign-data wrapper with OID %u"),
							object_id);
		case PROVENANCE_FOREIGN_SERVER:
			return psprintf(_("foreign server with OID %u"),
							object_id);
		case PROVENANCE_FUNCTION:
			return psprintf(_("function with OID %u"),
							object_id);
		case PROVENANCE_LANGUAGE:
			return psprintf(_("language with OID %u"),
							object_id);
		case PROVENANCE_OPCLASS:
			return psprintf(_("operator class with OID %u"),
							object_id);
		case PROVENANCE_OPERATOR:
			return psprintf(_("operator with OID %u"),
							object_id);
		case PROVENANCE_OPFAMILY:
			return psprintf(_("operator family with OID %u"),
							object_id);
		case PROVENANCE_POLICY:
			return psprintf(_("policy with OID %u"), object_id);
		case PROVENANCE_RULE:
			return psprintf(_("rule with OID %u"), object_id);
		case PROVENANCE_STATISTICS:
			return psprintf(_("statistics object with OID %u"),
							object_id);
		case PROVENANCE_SUBSCRIPTION:
			return psprintf(_("subscription with OID %u"),
							object_id);
		case PROVENANCE_PUBLICATION:
			return psprintf(_("publication with OID %u"),
							object_id);
		case PROVENANCE_TRANSFORM:
			return psprintf(_("transform with OID %u"),
							object_id);
		case PROVENANCE_TRIGGER:
			return psprintf(_("trigger with OID %u"),
							object_id);
		case PROVENANCE_TYPE:
			return psprintf(_("type with OID %u"), object_id);
		default:
			elog(ERROR, "unexpected provenance kind: %d", (int) kind);
	}
}

/*
 * Offset all ProvenanceIndex fields in a node tree in place.
 *
 * A node that the tree reaches by more than one path would be adjusted more
 * than once, so the tree must be one that has no such node, as the result of
 * copyObject or stringToNode is.
 */
void
OffsetProvenances(Node *node, ProvenanceIndex offset)
{
	Assert(offset >= 0);

	if (offset == 0)
		return;
	(void) query_or_expression_tree_walker(node,
										   OffsetProvenancesWalker,
										   &offset,
										   QTW_EXAMINE_RTES_BEFORE);
}

/*
 * Walker for OffsetProvenances.
 *
 * Every node type with a ProvenanceIndex field must be listed here.
 */
static bool
OffsetProvenancesWalker(Node *node, ProvenanceIndex *offset)
{
	if (node == NULL)
		return false;

	if (IsA(node, Query))
		return query_tree_walker((Query *) node,
								 OffsetProvenancesWalker,
								 offset,
								 QTW_EXAMINE_RTES_BEFORE);

	/* The contents of a range table entry are visited separately. */
	if (IsA(node, RangeTblEntry))
	{
		OffsetProvenanceIndex(&((RangeTblEntry *) node)->pidx, *offset);
		return false;
	}

	if (IsA(node, Aggref))
		OffsetProvenanceIndex(&((Aggref *) node)->pidx, *offset);
	else if (IsA(node, WindowFunc))
		OffsetProvenanceIndex(&((WindowFunc *) node)->pidx, *offset);
	else if (IsA(node, WindowFuncRunCondition))
		OffsetProvenanceIndex(&((WindowFuncRunCondition *) node)->pidx,
							  *offset);
	else if (IsA(node, FuncExpr))
		OffsetProvenanceIndex(&((FuncExpr *) node)->pidx, *offset);
	else if (IsA(node, OpExpr) || IsA(node, DistinctExpr) ||
			 IsA(node, NullIfExpr))
		OffsetProvenanceIndex(&((OpExpr *) node)->pidx, *offset);
	else if (IsA(node, ScalarArrayOpExpr))
		OffsetProvenanceIndex(&((ScalarArrayOpExpr *) node)->pidx, *offset);
	else if (IsA(node, CoerceViaIO))
		OffsetProvenanceIndex(&((CoerceViaIO *) node)->pidx, *offset);
	else if (IsA(node, CoerceToDomain))
		OffsetProvenanceIndex(&((CoerceToDomain *) node)->pidx, *offset);
	else if (IsA(node, RowCompareExpr))
	{
		RowCompareExpr *rc = (RowCompareExpr *) node;
		int			nops = list_length(rc->opnos);

		for (int i = 0; i < nops; i++)
			OffsetProvenanceIndex(&rc->pidxarr[i], *offset);
	}
	else if (IsA(node, MinMaxExpr))
		OffsetProvenanceIndex(&((MinMaxExpr *) node)->pidx, *offset);
	else if (IsA(node, JsonExpr))
		OffsetProvenanceIndex(&((JsonExpr *) node)->pidx, *offset);
	else if (IsA(node, CommonTableExpr))
		OffsetProvenanceIndex(&((CommonTableExpr *) node)->pidx, *offset);
	else if (IsA(node, XmlExpr))
		OffsetProvenanceIndex(&((XmlExpr *) node)->pidx, *offset);

	return expression_tree_walker(node,
								  OffsetProvenancesWalker,
								  offset);
}

/*
 * Offset one provenance index, for OffsetProvenancesWalker.
 *
 * PI_NEVER_EXECUTED is left alone.  Offset, it could become an index that is
 * in range, and fmgr_info would not report it if the tree were executed after
 * all.  Nobody should offset a tree that was read as never to be executed.
 */
static void
OffsetProvenanceIndex(ProvenanceIndex *pidx, ProvenanceIndex offset)
{
	Assert(*pidx >= 0);

	if (*pidx >= 0)
		*pidx += offset;
}
