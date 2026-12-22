/*-------------------------------------------------------------------------
 *
 * provenance.h
 *	  Provenance declarations.
 *
 * Provenance refers to the origin or history of ownership of an object;
 * in the case of PostgreSQL, our interest is in tracking the causal
 * links that have caused us to access a particular object or consider
 * performing a particular operation.
 *
 * For example, if a user enters the query SELECT * FROM some_rls_table
 * WHERE a = 1 and a row-level security policy introduces an additional
 * qual is_publicly_visible(status), the provenance of the equality operator
 * in a = 1 is the user's session, but the provenance of the call to
 * is_publicly_visible(id) is the row-level security policy.
 *
 * Provenance forms a chain that ultimately links back to the user's
 * session. In the example above, the equality operator in the qual
 * a = 1 is ultimately implemented by a function such as int4eq. So,
 * int4eq() is called because of the presence of the equality operator,
 * and the equality operator is called because of the user's session.
 * If the is_publicly_visible(status) call were inlined to produce a new
 * qual such as status > 0, ultimately calling the int4gt operator,
 * then the full provenance of that operator would be:
 *
 * (1) function int4gt, which was called because of
 * (2) operator >, which was called because of
 * (3) function is_publicly_visible, which was called because of
 * (4) the row-level security policy, which was called because of
 * (5) the user's session
 *
 * At each step of the chain, we track not only the object of origin but
 * the role OID responsible for it. Note that this role OID is *never*
 * the current user OID. That would tell us whose privileges are being
 * used to execute it, but provenance is meant to tell us who was in
 * control of the decision to execute it in the first place. In the
 * above example, the role OID for steps (1) and (2) will be the
 * bootstrap superuser, which owns those objects; the role OID for
 * step (3) is the owner of the function; the role OID for step (4) is
 * the owner of the relation, who controls the policies on it; and
 * the role OID for step 5 is GetSessionUserId().
 *
 * Portions Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * src/include/nodes/provenance.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PROVENANCE_H
#define PROVENANCE_H

#include "catalog/pg_authid_d.h"
#include "fmgr.h"
#include "nodes/nodes.h"

/*
 * Each ProvenanceEntry is identified by a ProvenanceKind, which identifies
 * the type of object from which the relevant reference originated.
 *
 * Many types of catalog objects contain exactly one provenance-relevant
 * reference; for example, a cast points to a single cast function and nothing
 * else, so a single enum value suffices.
 *
 * Some types of catalog objects, particularly relations, can refer to other
 * objects in multiple ways. For example, an index can have both index
 * predicates and index expressions, and it costs us nothing to be clear about
 * which is at issue.
 *
 * A few of these provenance kinds do not correspond to catalog objects at all.
 * In particular, PROVENANCE_SESSION is for top-level user inputs, and
 * PROVENANCE_FILESYSTEM is for queries read from disk.
 *
 * The PROVENANCE_SYSTEM_* kinds are system provenances. They label something
 * that originates from C code and the trusted computing base, and each is
 * named for the part of the system that is responsible. They have no object
 * OID, and their role is always the bootstrap superuser. A system provenance
 * can descend from some other provenance or be the root of a chain; see
 * GetSystemProvenances().
 *
 * These are the built-in kinds.  A loadable module can add system provenances
 * of its own with RegisterSystemProvenance(), so a ProvenanceKind is an
 * integer that can hold either one of these or a registered kind, all of
 * which are numbered from PROVENANCE_FIRST_REGISTERED.
 */
typedef enum BuiltinProvenanceKind
{
	PROVENANCE_ATTRDEFAULT,		/* pg_attrdef */
	PROVENANCE_CAST,			/* pg_cast */
	PROVENANCE_COLUMN,			/* pg_class, but per-column property */
	PROVENANCE_CONSTRAINT,		/* pg_constraint */
	PROVENANCE_EVENT_TRIGGER,	/* pg_event_trigger */
	PROVENANCE_FILESYSTEM,		/* server filesystem */
	PROVENANCE_FOREIGN_DATA_WRAPPER,	/* pg_foreign_data_wrapper */
	PROVENANCE_FOREIGN_SERVER,	/* pg_foreign_server */
	PROVENANCE_FOREIGN_TABLE,	/* pg_class with RELKIND_FOREIGN_TABLE */
	PROVENANCE_FUNCTION,		/* pg_proc */
	PROVENANCE_INDEX_DEFINITION,	/* for ALTER TABLE, recreating an index */
	PROVENANCE_INDEX_EXPRESSION,	/* pg_index.indxexprs */
	PROVENANCE_INDEX_PREDICATE, /* pg_index.indpred */
	PROVENANCE_INHERITANCE_PARENT,	/* pg_inherits.inhparent */
	PROVENANCE_LANGUAGE,		/* pg_language */
	PROVENANCE_MATERIALIZED_VIEW,	/* pg_class with RELKIND_MATVIEW */
	PROVENANCE_OPCLASS,			/* pg_opclass */
	PROVENANCE_OPERATOR,		/* pg_operator */
	PROVENANCE_OPFAMILY,		/* pg_opfamily */
	PROVENANCE_PARTITION_BOUND, /* pg_class.relpartbound */
	PROVENANCE_PARTITION_KEY,	/* pg_partitioned_table.partexprs */
	PROVENANCE_POLICY,			/* pg_policy */
	PROVENANCE_PROPERTY_GRAPH,	/* pg_class with RELKIND_PROPGRAPH */
	PROVENANCE_PUBLICATION,		/* pg_publication */
	PROVENANCE_RULE,			/* pg_rewrite */
	PROVENANCE_SESSION,			/* direct user input */
	PROVENANCE_STATISTICS,		/* pg_statistic_ext */
	PROVENANCE_SUBSCRIPTION,	/* pg_subscription */
	PROVENANCE_SYSTEM_ANALYZE,	/* called to compute statistics */
	PROVENANCE_SYSTEM_CATALOG,	/* called to look in a system catalog */
	PROVENANCE_SYSTEM_ENCODING_CONVERSION,	/* converts encodings */
	PROVENANCE_SYSTEM_EXECUTOR, /* chosen by the executor */
	PROVENANCE_SYSTEM_FOREIGN_DATA_WRAPPER_HANDLER, /* called as an FDW
													 * handler */
	PROVENANCE_SYSTEM_INDEX_AM, /* chosen by an index access method */
	PROVENANCE_SYSTEM_INDEX_AM_HANDLER, /* called as an index AM handler */
	PROVENANCE_SYSTEM_PARSE_ANALYSIS,	/* chosen by parse analysis */
	PROVENANCE_SYSTEM_PARTITIONING, /* called for a partition key */
	PROVENANCE_SYSTEM_PLANNER,	/* chosen by the planner */
	PROVENANCE_SYSTEM_RI,		/* called by a referential integrity check */
	PROVENANCE_SYSTEM_SORT,		/* called to sort */
	PROVENANCE_SYSTEM_SUBSCRIPTING_HANDLER, /* called as a type's subscripting
											 * handler */
	PROVENANCE_SYSTEM_TABLESAMPLE_HANDLER,	/* called as a tablesample method
											 * handler */
	PROVENANCE_SYSTEM_TABLE_AM_HANDLER, /* called as a table AM handler */
	PROVENANCE_SYSTEM_TEXT_SEARCH,	/* called by text search */
	PROVENANCE_SYSTEM_TYPE_CACHE,	/* found through the type cache */
	PROVENANCE_SYSTEM_TYPE_INPUT,	/* called as a type input function */
	PROVENANCE_SYSTEM_TYPE_MODIFIER_OUTPUT, /* called as a typmodout function */
	PROVENANCE_TRANSFORM,		/* pg_transform */
	PROVENANCE_TRIGGER,			/* pg_trigger */
	PROVENANCE_TYPE,			/* pg_type */
	PROVENANCE_FIRST_REGISTERED,
} BuiltinProvenanceKind;

typedef int ProvenanceKind;

/*
 * An index into a Provenances object.
 */
typedef int ProvenanceIndex;

/*
 * The owner of an object that an expression node refers to, kept on the node
 * so that the object can be added to a provenance chain without a catalog
 * lookup.  InvalidOid means not yet looked up.  When a stored tree is read
 * back with new provenance indexes, these are reset to InvalidOid, because
 * the object's owner may have changed since the tree was stored.
 */
typedef Oid ProvenanceOwner;

/*
 * Special provenance index that can be used whenever it's believed that
 * the expression tree being constructed will never be executed.
 */
#define PI_NEVER_EXECUTED	(-100)

/*
 * A ProvenanceEntry represents one link in a chain of provenance.
 *
 * prov_kind identifies what type of object this entry refers to.
 *
 * prov_object_id is the OID of the relevant catalog entry (e.g. a pg_proc
 * OID for PROVENANCE_FUNCTION, a pg_class OID for relation-based kinds).
 * For PROVENANCE_SESSION and PROVENANCE_FILESYSTEM, it is InvalidOid.
 *
 * prov_role_id is the OID of the PostgreSQL role that we judge to be in
 * control of that origin.
 *
 * prov_parent_index is the index within a single Provenances object of the
 * next link in the provenance chain. Every Provenances object should have
 * exactly one entry where this link is self-referential, which should be
 * the root of every provenance chain represented by that object.
 *
 * prov_sole_role_id is InvalidOid if there are two or more role OIDs other
 * than BOOTSTRAP_SUPERUSERID in the provenance chain that terminates at
 * this entry. If there is exactly one such role OID, then this is that role
 * OID. If there are no such role OIDs, then this is BOOTSTRAP_SUPERUSERID.
 * Intuitively, whenever this is not InvalidOid, it's the only role OID
 * that matters for purposes of checking trust: everyone must trust the
 * bootstrap superuser by necessity. This covers only the part of the chain
 * that is in the same Provenances object; use ProvenanceSoleRole() to take
 * account of the object's parent, if it has one.
 *
 * Exception: Casts have no owner, and control is shared between the roles
 * that own the source and target type. prov_role_id is always recorded as
 * InvalidOid, but prov_sole_role_id is computed as if both the source
 * and target type owners were included in the chain. In the common case
 * where users execute only their own code and built-in objects, this
 * preserves the invariant that prov_sole_role_id gives us the only role
 * OID with which we need to be concerned.
 */
typedef struct ProvenanceEntry
{
	ProvenanceKind prov_kind;
	Oid			prov_object_id;
	Oid			prov_role_id;
	ProvenanceIndex prov_parent_index;
	Oid			prov_sole_role_id;
} ProvenanceEntry;

/*
 * A Provenances object represents a set of related provenances. To identify
 * the provenance of some function call or other entity in particular, you
 * need a Provenances object and an index into the "entries" array.
 *
 * The initial provenance chain created when initializing a Provenances object
 * always begins at index 0. Subsequently-added provenances will point back,
 * directly or indirectly, to this root entry.
 *
 * Normally every chain ends at the root entry. If 'parent' is not NULL, the
 * root's chain continues at 'parent_index' within that object instead. This
 * is for a plan or compiled expression that is kept and used more than once:
 * its provenance indexes refer to entries of its own object, and whatever
 * led to the present use is in the parent, which can be different for each
 * use. See InitProvenancesFromCache(). No provenance index can refer to an
 * entry of the parent.
 */
typedef struct Provenances
{
	pg_node_attr(custom_copy_equal, custom_read_write, no_query_jumble)
	NodeTag		type;
	int			length;			/* number of entries currently present */
	int			max_length;		/* allocated length of entries[] */
	ProvenanceEntry *entries;	/* re-allocatable array of entries */
	struct Provenances *parent; /* where root chain continues, or NULL */
	ProvenanceIndex parent_index;	/* index within parent */
} Provenances;

/*
 * What SetProvenancesCaller() replaced, for RestoreProvenancesCaller().
 */
typedef struct ProvenancesCaller
{
	ProvenanceEntry root;
	Provenances *parent;
	ProvenanceIndex parent_index;
} ProvenancesCaller;

/*
 * A shared Provenances object, as returned by GetSystemProvenances(), is
 * read-only. Use InitProvenances() to get a copy that can be extended.
 */
#define ProvenancesAreShared(provenances) \
	((provenances)->max_length == 0)

/*
 * Constructor functions.
 */
extern Provenances *InitProvenancesForBootstrap(void);
extern Provenances *InitProvenancesForSession(void);
extern Provenances *InitProvenances(Provenances *parent,
									ProvenanceIndex parent_index);
extern Provenances *InitProvenancesNoCopy(Provenances *parent,
										  ProvenanceIndex parent_index);
extern Provenances *InitProvenancesFromCache(Provenances *cache_provenances,
											 Provenances *parent,
											 ProvenanceIndex parent_index);
extern Provenances *InitProvenancesForCache(ProvenanceKind kind,
											Oid object_id,
											Oid role_id);
extern Provenances *InitProvenancesForFunctionCall(FunctionCallInfo fcinfo);
extern void ProvenanceParentForFunctionCall(Provenances *call_provenances,
											Oid maker,
											Provenances **parent,
											ProvenanceIndex *parent_index);
extern Provenances *InitProvenancesForSubscription(Oid suboid,
												   Oid subowner);
extern Provenances *InitProvenancesForSystem(ProvenanceKind kind);
extern Provenances *InitProvenancesForCacheWithCaller(ProvenanceKind system_kind,
													  ProvenanceKind kind,
													  Oid object_id,
													  Oid role_id,
													  ProvenanceIndex *pidx);
extern void SetProvenancesCaller(Provenances *provenances,
								 FunctionCallInfo fcinfo,
								 ProvenanceKind system_kind,
								 ProvenancesCaller *save);
extern void RestoreProvenancesCaller(Provenances *provenances,
									 const ProvenancesCaller *save);
extern Provenances *ProvenancesForSystemOperator(ProvenanceKind kind,
												 Oid opno, Oid oprowner,
												 ProvenanceIndex *pidx);
extern Provenances *GetSystemProvenances(ProvenanceKind kind);
extern ProvenanceKind RegisterSystemProvenance(const char *name);
extern const char *GetRegisteredProvenanceName(ProvenanceKind kind);
extern ProvenanceIndex GetProvenance(Provenances *provenances,
									 ProvenanceKind kind, Oid object_id,
									 Oid role_id,
									 ProvenanceIndex parent_index);
extern void RemoveLastProvenance(Provenances *provenances,
								 ProvenanceIndex index);
extern ProvenanceIndex AppendProvenances(Provenances *provenances,
										 Provenances *new_provenances,
										 ProvenanceIndex parent_index);
extern ProvenanceIndex ProvenanceForCast(Provenances *provenances,
										 Oid object_id, Oid source_owner,
										 Oid target_owner,
										 ProvenanceIndex parent_index);
extern ProvenanceIndex ProvenanceForOperatorFunction(Provenances *provenances,
													 Oid opno, Oid oprowner,
													 ProvenanceIndex pidx);
extern ProvenanceIndex ProvenanceForTransformFunction(Provenances *provenances,
													  Oid typid, Oid langid,
													  ProvenanceIndex pidx);
extern ProvenanceIndex ProvenanceForRelationColumn(Provenances *provenances,
												   Oid relid,
												   ProvenanceIndex pidx);
extern ProvenanceIndex ProvenanceForTypeIOFunction(Provenances *provenances,
												   Oid typid, Oid typowner,
												   ProvenanceIndex pidx);

/* Formatting function. */
extern ProvenanceIndex ProvenanceForSystem(Provenances *provenances,
										   ProvenanceKind kind,
										   ProvenanceIndex pidx);
extern bool ProvenanceChainNext(Provenances **provenances,
								ProvenanceIndex *pidx);
extern ProvenanceEntry *ProvenanceChainEnd(Provenances *provenances,
										   ProvenanceIndex pidx);
extern bool ProvenanceKindCanEndChain(ProvenanceKind kind);
extern bool ProvenanceChainsEqual(Provenances *provenances1,
								  ProvenanceIndex pidx1,
								  Provenances *provenances2,
								  ProvenanceIndex pidx2);
extern Oid	ProvenanceSoleRole(Provenances *provenances,
							   ProvenanceIndex pidx);
extern char *DescribeProvenance(ProvenanceKind kind, Oid object_id);

/* Adjust provenance indexes in place. */
extern void OffsetProvenances(Node *node, ProvenanceIndex offset);

/*
 * Constructor macros for provenances objects.
 */
#define InitProvenancesForForeignTableCache(rel) \
	InitProvenancesForCache(PROVENANCE_FOREIGN_TABLE, \
							RelationGetRelid((rel)), \
							(rel)->rd_rel->relowner)
#define InitProvenancesForIndexExpressionCache(rel) \
	InitProvenancesForCache(PROVENANCE_INDEX_EXPRESSION, \
							RelationGetRelid((rel)), \
							(rel)->rd_rel->relowner)
#define InitProvenancesForIndexPredicateCache(rel) \
	InitProvenancesForCache(PROVENANCE_INDEX_PREDICATE, \
							RelationGetRelid((rel)), \
							(rel)->rd_rel->relowner)
#define InitProvenancesForPartitionKeyCache(rel) \
	InitProvenancesForCache(PROVENANCE_PARTITION_KEY, \
							RelationGetRelid((rel)), \
							(rel)->rd_rel->relowner)

/*
 * Constructor macros for provenance entries.
 */
#define ProvenanceForAttrDefault(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_ATTRDEFAULT, \
				  (oid), (owner), (pidx))
#define ProvenanceForColumn(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_COLUMN, \
				  (oid), (owner), (pidx))
/* An operator that is its own commutator is not there because of itself. */
#define ProvenanceForCommutedOperator(provenances, oid, owner, commutator, pidx) \
	((commutator) == (oid) ? (pidx) : \
	 ProvenanceForOperator((provenances), (oid), (owner), (pidx)))
#define ProvenanceForConstraint(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_CONSTRAINT, \
				  (oid), (owner), (pidx))
#define ProvenanceForEventTrigger(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_EVENT_TRIGGER, \
				  (oid), (owner), (pidx))
#define ProvenanceForFileSystem(provenances, pidx) \
	GetProvenance((provenances), PROVENANCE_FILESYSTEM, \
				  InvalidOid, BOOTSTRAP_SUPERUSERID, pidx)
#define ProvenanceForForeignDataWrapper(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_FOREIGN_DATA_WRAPPER, \
				  (oid), (owner), (pidx))
#define ProvenanceForForeignServer(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_FOREIGN_SERVER, \
				  (oid), (owner), (pidx))
#define ProvenanceForForeignTable(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_FOREIGN_TABLE, \
				  (oid), (owner), (pidx))
#define ProvenanceForFunction(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_FUNCTION, \
				  (oid), (owner), (pidx))
#define ProvenanceForFmgrInfo(provenances, fcinfo, pidx) \
	ProvenanceForFunction((provenances), (fcinfo)->flinfo->fn_oid, \
						  (fcinfo)->flinfo->fn_owner, (pidx))
#define ProvenanceForIndexDefinition(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_INDEX_DEFINITION, \
				  (oid), (owner), (pidx))
#define ProvenanceForIndexExpression(provenances, rel, pidx) \
	GetProvenance((provenances), PROVENANCE_INDEX_EXPRESSION, \
				  RelationGetRelid((rel)), (rel)->rd_rel->relowner, (pidx))
#define ProvenanceForIndexPredicate(provenances, rel, pidx) \
	GetProvenance((provenances), PROVENANCE_INDEX_PREDICATE, \
				  RelationGetRelid((rel)), (rel)->rd_rel->relowner, (pidx))
#define ProvenanceForInheritanceParent(provenances, rel, pidx) \
	GetProvenance((provenances), PROVENANCE_INHERITANCE_PARENT, \
				  RelationGetRelid((rel)), (rel)->rd_rel->relowner, (pidx))
#define ProvenanceForLanguage(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_LANGUAGE, \
				  (oid), (owner), (pidx))
#define ProvenanceForMaterializedView(provenances, rel, pidx) \
	GetProvenance((provenances), PROVENANCE_MATERIALIZED_VIEW, \
				  RelationGetRelid((rel)), (rel)->rd_rel->relowner, (pidx))
#define ProvenanceForOpclass(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_OPCLASS, \
				  (oid), (owner), (pidx))
#define ProvenanceForOperator(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_OPERATOR, \
				  (oid), (owner), (pidx))
#define ProvenanceForOpfamily(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_OPFAMILY, \
				  (oid), (owner), (pidx))
#define ProvenanceForPartitionBound(provenances, rel, pidx) \
	GetProvenance((provenances), PROVENANCE_PARTITION_BOUND, \
				  RelationGetRelid((rel)), (rel)->rd_rel->relowner, (pidx))
#define ProvenanceForPartitionKey(provenances, rel, pidx) \
	GetProvenance((provenances), PROVENANCE_PARTITION_KEY, \
				  RelationGetRelid((rel)), (rel)->rd_rel->relowner, (pidx))
#define ProvenanceForPolicy(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_POLICY, \
				  (oid), (owner), (pidx))
#define ProvenanceForPropertyGraph(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_PROPERTY_GRAPH, \
				  (oid), (owner), (pidx))
#define ProvenanceForPublication(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_PUBLICATION, \
				  (oid), (owner), (pidx))
#define ProvenanceForRule(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_RULE, \
				  (oid), (owner), (pidx))
#define ProvenanceForStatistics(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_STATISTICS, \
				  (oid), (owner), (pidx))
#define ProvenanceForTransform(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_TRANSFORM, \
				  (oid), (owner), (pidx))
#define ProvenanceForTrigger(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_TRIGGER, \
				  (oid), (owner), (pidx))
#define ProvenanceForSubscription(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_SUBSCRIPTION, \
				  (oid), (owner), (pidx))
#define ProvenanceForType(provenances, oid, owner, pidx) \
	GetProvenance((provenances), PROVENANCE_TYPE, \
				  (oid), (owner), (pidx))

#endif
