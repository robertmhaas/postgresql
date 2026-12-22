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
 * Portions Copyright (c) 2026, PostgreSQL Global Development Group
 *
 * IDENTIFICATION
 *		src/test/modules/test_provenance/test_provenance.c
 *
 * -------------------------------------------------------------------------
 */

#include "postgres.h"

#include "catalog/pg_authid_d.h"
#include "commands/event_trigger.h"
#include "commands/trigger.h"
#include "fmgr.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "nodes/provenance.h"
#include "nodes/supportnodes.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/tuplestore.h"

PG_MODULE_MAGIC;

PG_FUNCTION_INFO_V1(prov_datum);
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
PG_FUNCTION_INFO_V1(prov_int4_pl);
PG_FUNCTION_INFO_V1(prov_int4_srf);
PG_FUNCTION_INFO_V1(prov_support);
PG_FUNCTION_INFO_V1(prov_event_trigger);
PG_FUNCTION_INFO_V1(prov_trigger);
PG_FUNCTION_INFO_V1(prov_registered_round_trip);

static void report_provenance(FunctionCallInfo fcinfo);
static char *describe_chain(Provenances *provenances, ProvenanceIndex pidx);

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
 * Describe a provenance chain, from the given index back to the root.
 *
 * The bootstrap superuser's name depends on who ran initdb, so we don't
 * print it.  Nor do we print the OID that is part of the name of a foreign
 * key's trigger, or that stands in for the name of an object that no longer
 * exists.
 */
static char *
describe_chain(Provenances *provenances, ProvenanceIndex pidx)
{
	StringInfoData buf;
	const char *ri_prefix = "RI_ConstraintTrigger_";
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
		ri_name = strstr(description, ri_prefix);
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
