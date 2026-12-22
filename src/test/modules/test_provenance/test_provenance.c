/*--------------------------------------------------------------------------
 *
 * test_provenance.c
 *		Functions that report the provenance with which they were called.
 *
 * Each function here does something trivial, but first raises a NOTICE that
 * shows the provenance chain stored in its FmgrInfo. A test can create SQL
 * functions on top of these under any name and owner, and then use them as
 * ordinary functions, operator implementations, trigger functions and so
 * on, to see what chain reaches a function called in that way.
 *
 * The module can also check every function call against the functions that
 * are running at the time: see _PG_init().
 *
 * Portions Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *		src/test/modules/test_provenance/test_provenance.c
 *
 * -------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/htup_details.h"
#include "access/transam.h"
#include "catalog/pg_authid_d.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_type_d.h"
#include "commands/event_trigger.h"
#include "commands/trigger.h"
#include "executor/functions.h"
#include "fmgr.h"
#include "foreign/fdwapi.h"
#include "foreign/foreign.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "nodes/provenance.h"
#include "nodes/supportnodes.h"
#include "tcop/tcopprot.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/syscache.h"
#include "utils/tuplestore.h"

PG_MODULE_MAGIC;

PG_FUNCTION_INFO_V1(prov_datum);
PG_FUNCTION_INFO_V1(prov_void);
PG_FUNCTION_INFO_V1(prov_conninfo);
PG_FUNCTION_INFO_V1(prov_zero);
PG_FUNCTION_INFO_V1(prov_int4);
PG_FUNCTION_INFO_V1(prov_int4_diff);
PG_FUNCTION_INFO_V1(prov_int4_eq);
PG_FUNCTION_INFO_V1(prov_int4_ne);
PG_FUNCTION_INFO_V1(prov_int4_lt);
PG_FUNCTION_INFO_V1(prov_int4_gt);
PG_FUNCTION_INFO_V1(prov_int4_cmp);
PG_FUNCTION_INFO_V1(prov_int4_hash);
PG_FUNCTION_INFO_V1(prov_int4_in);
PG_FUNCTION_INFO_V1(prov_int4_out);
PG_FUNCTION_INFO_V1(prov_int4_recv);
PG_FUNCTION_INFO_V1(prov_int4_send);
PG_FUNCTION_INFO_V1(prov_int4_pl);
PG_FUNCTION_INFO_V1(prov_int4_srf);
PG_FUNCTION_INFO_V1(prov_support);
PG_FUNCTION_INFO_V1(prov_inline_support);
PG_FUNCTION_INFO_V1(prov_event_trigger);
PG_FUNCTION_INFO_V1(prov_trigger);
PG_FUNCTION_INFO_V1(prov_import_handler);
PG_FUNCTION_INFO_V1(prov_registered_round_trip);
PG_FUNCTION_INFO_V1(prov_describe_kinds);

/* Functions being called that are not built in, most recent last. */
#define MAX_RUNNING_FUNCTIONS 256
static Oid	running_functions[MAX_RUNNING_FUNCTIONS];
static int	num_running_functions = 0;
static bool check_running = false;

static needs_fmgr_hook_type prev_needs_fmgr_hook = NULL;
static fmgr_hook_type prev_fmgr_hook = NULL;

static void report_provenance(FunctionCallInfo fcinfo);
static List *prov_import_foreign_schema(ImportForeignSchemaStmt *stmt,
										Oid serverOid);
static char *describe_chain(Provenances *provenances, ProvenanceIndex pidx);
static bool prov_needs_fmgr_hook(Oid functionId);
static void prov_fmgr_hook(FmgrHookEventType event, FmgrInfo *flinfo,
						   Datum *arg);
static bool function_is_checked(Oid functionId);
static void check_running_functions(FmgrInfo *flinfo);

/*
 * Return the argument.
 */
Datum
prov_int4(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_INT32(PG_GETARG_INT32(0));
}

/*
 * Return the argument, whatever its type.
 */
Datum
prov_datum(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_DATUM(PG_GETARG_DATUM(0));
}

/*
 * Report and do nothing, for use as a validator or an inline handler.
 */
Datum
prov_void(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_VOID();
}

/*
 * Report and return zero, for use as a type modifier input function or an
 * encoding conversion function.
 */
Datum
prov_zero(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_INT32(0);
}

/*
 * Report and return a connection string, for use as a foreign-data wrapper's
 * connection function.
 */
Datum
prov_conninfo(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_TEXT_P(cstring_to_text("host=/nowhere port=1 dbname=nowhere password=none"));
}

/*
 * Difference, for use as a range type's subtype difference function.
 */
Datum
prov_int4_diff(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_FLOAT8((float8) PG_GETARG_INT32(0) - PG_GETARG_INT32(1));
}

/*
 * Comparisons, for use as operator implementations.
 */
Datum
prov_int4_eq(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_BOOL(PG_GETARG_INT32(0) == PG_GETARG_INT32(1));
}

Datum
prov_int4_ne(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_BOOL(PG_GETARG_INT32(0) != PG_GETARG_INT32(1));
}

Datum
prov_int4_lt(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_BOOL(PG_GETARG_INT32(0) < PG_GETARG_INT32(1));
}

Datum
prov_int4_gt(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_BOOL(PG_GETARG_INT32(0) > PG_GETARG_INT32(1));
}

/*
 * Comparison and hashing, for use as operator class support functions.
 */
Datum
prov_int4_cmp(PG_FUNCTION_ARGS)
{
	int32		a = PG_GETARG_INT32(0);
	int32		b = PG_GETARG_INT32(1);

	report_provenance(fcinfo);
	PG_RETURN_INT32((a > b) - (a < b));
}

Datum
prov_int4_hash(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_INT32(PG_GETARG_INT32(0));
}

/*
 * Input and output, for a type that is stored like int4.
 */
Datum
prov_int4_in(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	return DirectFunctionCall1(int4in, PG_GETARG_DATUM(0));
}

Datum
prov_int4_out(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	return DirectFunctionCall1(int4out, PG_GETARG_DATUM(0));
}

Datum
prov_int4_recv(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	return DirectFunctionCall1(int4recv, PG_GETARG_DATUM(0));
}

Datum
prov_int4_send(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	return DirectFunctionCall1(int4send, PG_GETARG_DATUM(0));
}

/*
 * Addition, for use as an aggregate's transition function.
 */
Datum
prov_int4_pl(PG_FUNCTION_ARGS)
{
	report_provenance(fcinfo);
	PG_RETURN_INT32(PG_GETARG_INT32(0) + PG_GETARG_INT32(1));
}

/*
 * Return the argument as a set of one row.
 */
Datum
prov_int4_srf(PG_FUNCTION_ARGS)
{
	ReturnSetInfo *rsinfo = (ReturnSetInfo *) fcinfo->resultinfo;
	Datum		value = PG_GETARG_DATUM(0);
	bool		isnull = false;

	report_provenance(fcinfo);

	InitMaterializedSRF(fcinfo, MAT_SRF_USE_EXPECTED_DESC);
	tuplestore_putvalues(rsinfo->setResult, rsinfo->setDesc, &value, &isnull);

	return (Datum) 0;
}

/*
 * A planner support function that declines every request.  It reports only
 * the request to simplify, which the planner makes once for each call.
 */
Datum
prov_support(PG_FUNCTION_ARGS)
{
	Node	   *rawreq = (Node *) PG_GETARG_POINTER(0);

	if (IsA(rawreq, SupportRequestSimplify))
		report_provenance(fcinfo);

	PG_RETURN_POINTER(NULL);
}

/*
 * A planner support function that replaces a call of its function in FROM
 * with a query that calls evil_f on the function's first argument.
 */
Datum
prov_inline_support(PG_FUNCTION_ARGS)
{
	Node	   *rawreq = (Node *) PG_GETARG_POINTER(0);
	SupportRequestInlineInFrom *req;
	FuncExpr   *fexpr;
	const char *sql = "SELECT evil_f($1)";
	SQLFunctionParseInfoPtr pinfo;
	List	   *raw_parsetrees;
	List	   *querytrees;

	if (!IsA(rawreq, SupportRequestInlineInFrom))
		PG_RETURN_POINTER(NULL);

	req = (SupportRequestInlineInFrom *) rawreq;
	fexpr = (FuncExpr *) req->rtfunc->funcexpr;
	pinfo = prepare_sql_fn_parse_info(req->proc, (Node *) fexpr,
									  fexpr->inputcollid);
	raw_parsetrees = pg_parse_query(sql);
	req->provenances = InitProvenancesForCache(PROVENANCE_FUNCTION,
											   fcinfo->flinfo->fn_oid,
											   fcinfo->flinfo->fn_owner);
	querytrees =
		pg_analyze_and_rewrite_withcb(linitial(raw_parsetrees), sql,
									  (ParserSetupHook) sql_fn_parser_setup,
									  pinfo, NULL, req->provenances);

	PG_RETURN_POINTER(linitial(querytrees));
}

/*
 * An event trigger function that does nothing.
 */
Datum
prov_event_trigger(PG_FUNCTION_ARGS)
{
	if (!CALLED_AS_EVENT_TRIGGER(fcinfo))
		elog(ERROR, "prov_event_trigger: not called by event trigger manager");

	report_provenance(fcinfo);

	PG_RETURN_NULL();
}

/*
 * A trigger function that changes nothing.
 */
Datum
prov_trigger(PG_FUNCTION_ARGS)
{
	TriggerData *trigdata = (TriggerData *) fcinfo->context;

	if (!CALLED_AS_TRIGGER(fcinfo))
		elog(ERROR, "prov_trigger: not called by trigger manager");

	report_provenance(fcinfo);

	if (TRIGGER_FIRED_BY_UPDATE(trigdata->tg_event))
		return PointerGetDatum(trigdata->tg_newtuple);
	return PointerGetDatum(trigdata->tg_trigtuple);
}

/*
 * The handler of a foreign-data wrapper that can do nothing but IMPORT
 * FOREIGN SCHEMA.
 */
Datum
prov_import_handler(PG_FUNCTION_ARGS)
{
	FdwRoutine *routine = makeNode(FdwRoutine);

	routine->ImportForeignSchema = prov_import_foreign_schema;

	PG_RETURN_POINTER(routine);
}

/*
 * Import one table, named for the remote schema, with an option for the
 * wrapper's validator to look at.
 */
static List *
prov_import_foreign_schema(ImportForeignSchemaStmt *stmt, Oid serverOid)
{
	ForeignServer *server = GetForeignServer(serverOid);
	char	   *command;

	command = psprintf("CREATE FOREIGN TABLE %s (a int4) SERVER %s OPTIONS (a 'b')",
					   quote_identifier(stmt->remote_schema),
					   quote_identifier(server->servername));

	return list_make1(command);
}

/*
 * Register a system provenance with the given name, write out a chain that
 * starts from it, read that back in, and describe the result.
 */
Datum
prov_registered_round_trip(PG_FUNCTION_ARGS)
{
	char	   *name = text_to_cstring(PG_GETARG_TEXT_PP(0));
	ProvenanceKind kind = RegisterSystemProvenance(name);
	Provenances *provenances;
	ProvenanceIndex pidx;
	Provenances *result;

	provenances = InitProvenances(GetSystemProvenances(kind), 0);
	pidx = ProvenanceForFmgrInfo(provenances, fcinfo, 0);
	result = stringToNode(nodeToString(provenances), -1);

	PG_RETURN_TEXT_P(cstring_to_text(describe_chain(result, pidx)));
}

/*
 * Describe an entry of every built-in kind, one to a line, for an object
 * that does not exist.
 */
Datum
prov_describe_kinds(PG_FUNCTION_ARGS)
{
	StringInfoData buf;

	initStringInfo(&buf);
	for (int kind = 0; kind < PROVENANCE_FIRST_REGISTERED; kind++)
	{
		if (kind > 0)
			appendStringInfoChar(&buf, '\n');
		appendStringInfoString(&buf, DescribeProvenance(kind, 1));
	}

	PG_RETURN_TEXT_P(cstring_to_text(buf.data));
}

/*
 * Raise a NOTICE showing the provenance with which we were called.
 *
 * To keep the output independent of the number of rows, we report a call
 * through a given FmgrInfo only if the provenance differs from what we
 * reported for the call before.  It can differ when the FmgrInfo is part of
 * something that is kept and used by more than one caller.
 */
static void
report_provenance(FunctionCallInfo fcinfo)
{
	FmgrInfo   *flinfo = fcinfo->flinfo;
	char	   *chain;

	if (flinfo->fn_provenances == NULL)
		chain = "no provenance";
	else
		chain = describe_chain(flinfo->fn_provenances, flinfo->fn_pidx);

	if (flinfo->fn_extra != NULL && strcmp(flinfo->fn_extra, chain) == 0)
		return;
	flinfo->fn_extra = MemoryContextStrdup(flinfo->fn_mcxt, chain);

	ereport(NOTICE,
			errmsg("%s: %s", get_func_name(flinfo->fn_oid), chain));
}

/*
 * Arrange to see every call of a function that is not built in, so as to
 * check it against the functions that are running, if the setting below is
 * turned on: see check_running_functions().  That is a check to be run over
 * other tests, with their expected output ignored: among other things, it
 * keeps SQL functions from being inlined.  It has to be on from the start of
 * the session, for instance with
 *
 * PGOPTIONS='-c session_preload_libraries=test_provenance
 *		-c test_provenance.check_running_functions=on'
 */
void
_PG_init(void)
{
	DefineCustomBoolVariable("test_provenance.check_running_functions",
							 "Checks each function call against the functions that are running.",
							 NULL,
							 &check_running,
							 false,
							 PGC_SUSET,
							 0,
							 NULL, NULL, NULL);
	MarkGUCPrefixReserved("test_provenance");

	prev_needs_fmgr_hook = needs_fmgr_hook;
	needs_fmgr_hook = prov_needs_fmgr_hook;
	prev_fmgr_hook = fmgr_hook;
	fmgr_hook = prov_fmgr_hook;
}

static bool
prov_needs_fmgr_hook(Oid functionId)
{
	if (check_running && function_is_checked(functionId))
		return true;

	return prev_needs_fmgr_hook ? prev_needs_fmgr_hook(functionId) : false;
}

/*
 * We use the hook's private datum to remember whether the function was put on
 * the list, since the catalogs can't be consulted when the call has failed.
 */
static void
prov_fmgr_hook(FmgrHookEventType event, FmgrInfo *flinfo, Datum *arg)
{
	if (event == FHET_START)
	{
		*arg = BoolGetDatum(check_running &&
							function_is_checked(flinfo->fn_oid));
		if (DatumGetBool(*arg))
		{
			check_running_functions(flinfo);
			if (num_running_functions < MAX_RUNNING_FUNCTIONS)
				running_functions[num_running_functions] = flinfo->fn_oid;
			num_running_functions++;
		}
	}
	else if (DatumGetBool(*arg))
		num_running_functions--;

	if (prev_fmgr_hook)
		prev_fmgr_hook(event, flinfo, arg);
}

/*
 * Should this function be on the list of running functions?
 *
 * Built-in functions are left out, and so is one that takes an argument of
 * type internal: SQL can't name it, so it is never there because someone
 * asked for it by name.  A language's inline handler is the common case.
 */
static bool
function_is_checked(Oid functionId)
{
	HeapTuple	tuple;
	Form_pg_proc procform;
	bool		result = true;

	if (functionId < FirstNormalObjectId)
		return false;

	tuple = SearchSysCache1(PROCOID, ObjectIdGetDatum(functionId));
	if (!HeapTupleIsValid(tuple))
		return false;
	procform = (Form_pg_proc) GETSTRUCT(tuple);
	for (int i = 0; i < procform->pronargs; i++)
	{
		if (procform->proargtypes.values[i] == INTERNALOID)
			result = false;
	}
	ReleaseSysCache(tuple);

	return result;
}

/*
 * Log it if a function that is running is missing from the provenance chain
 * of a function that is about to be called.
 *
 * Whatever is running had a hand in the call, so the new function's chain
 * should pass through each running function, the most recently called one
 * first.  The exception is a chain that by design does not say how the call
 * came about, which is one that ends somewhere other than a session.
 */
static void
check_running_functions(FmgrInfo *flinfo)
{
	Provenances *provenances = flinfo->fn_provenances;
	ProvenanceIndex pidx = flinfo->fn_pidx;
	int			depth = num_running_functions;
	ProvenanceEntry *pentry;

	if (provenances == NULL || depth == 0 || depth > MAX_RUNNING_FUNCTIONS)
		return;
	pentry = ProvenanceChainEnd(provenances, pidx);
	if (pentry->prov_kind != PROVENANCE_SESSION)
		return;

	do
	{
		pentry = &provenances->entries[pidx];
		if (depth > 0 && pentry->prov_kind == PROVENANCE_FUNCTION &&
			pentry->prov_object_id == running_functions[depth - 1])
			depth--;
	} while (ProvenanceChainNext(&provenances, &pidx));

	if (depth > 0)
		ereport(LOG,
				errmsg("function %u is running, but is not in the provenance chain of function %u: %s",
					   running_functions[depth - 1], flinfo->fn_oid,
					   describe_chain(flinfo->fn_provenances,
									  flinfo->fn_pidx)));
}

/*
 * Describe a provenance chain, from the given index back to the root.
 *
 * The bootstrap superuser's name depends on who ran initdb, so we don't
 * print it.  Nor do we print the OID that is part of the name of a
 * constraint's trigger, or that stands in for the name of an object that no
 * longer exists.
 */
static char *
describe_chain(Provenances *provenances, ProvenanceIndex pidx)
{
	StringInfoData buf;
	const char *trigger_prefix = "_ConstraintTrigger_";
	const char *oid_prefix = " with OID ";

	initStringInfo(&buf);

	for (;;)
	{
		ProvenanceEntry *pentry = &provenances->entries[pidx];
		Oid			roleid = pentry->prov_role_id;
		char	   *description;
		char	   *ri_name;

		description = DescribeProvenance(pentry->prov_kind,
										 pentry->prov_object_id);
		ri_name = strstr(description, trigger_prefix);
		if (ri_name == NULL)
			ri_name = strstr(description, oid_prefix);
		if (ri_name != NULL)
		{
			char	   *digits = ri_name + strcspn(ri_name, "0123456789");

			appendBinaryStringInfo(&buf, description, digits - description);
			appendStringInfoString(&buf, "NNN");
			description = digits + strspn(digits, "0123456789");
		}
		appendStringInfoString(&buf, description);

		if (roleid == BOOTSTRAP_SUPERUSERID)
			appendStringInfoString(&buf, " (bootstrap superuser)");
		else if (!OidIsValid(roleid))
			appendStringInfoString(&buf, " (no role)");
		else
			appendStringInfo(&buf, " (role: %s)",
							 GetUserNameFromId(roleid, false));

		if (!ProvenanceChainNext(&provenances, &pidx))
			break;

		appendStringInfoString(&buf, " <- ");
	}

	return buf.data;
}
