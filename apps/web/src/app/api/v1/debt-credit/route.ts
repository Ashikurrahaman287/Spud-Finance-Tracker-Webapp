import { apiError, success } from '@/lib/api/response';
import { getAuthenticatedUserId } from '@/lib/api/session';
import { createSupabaseServerClient } from '@/lib/supabase/server';

export const dynamic = 'force-dynamic';

const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const AMOUNT_PATTERN = /^\d{1,13}(?:\.\d{1,3})?$/;

function validDate(value: unknown): value is string {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const parsed = new Date(`${value}T00:00:00.000Z`);
  return Number.isFinite(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

function validAmount(value: unknown, positive: boolean): value is string {
  return typeof value === 'string' && AMOUNT_PATTERN.test(value) &&
    (positive ? Number(value) > 0 : Number(value) >= 0);
}

async function getWorkspaceContext(userId: string) {
  const supabase = await createSupabaseServerClient();
  const { data: membership, error } = await supabase
    .from('workspace_members')
    .select('workspace_id,role,workspaces(timezone)')
    .eq('user_id', userId)
    .eq('status', 'active')
    .order('joined_at', { ascending: true })
    .limit(1)
    .maybeSingle();
  return { supabase, membership, error };
}

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, 'UNAUTHENTICATED', 'Authentication is required', 401);
  const url = new URL(request.url);
  const recordType = url.searchParams.get('type') ?? 'debt';
  const recordId = url.searchParams.get('id');
  const includeSettled = url.searchParams.get('all') === 'true';
  const includeHistory = url.searchParams.get('history') === 'true';
  const search = (url.searchParams.get('search') ?? '').trim().slice(0, 100);
  if (recordType !== 'debt' && recordType !== 'credit') {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid record type', 400);
  }
  if (recordId && !UUID_PATTERN.test(recordId)) {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid record id', 400);
  }

  const { supabase, membership, error: membershipError } = await getWorkspaceContext(userId);
  if (membershipError) return apiError(request, 'INTERNAL_ERROR', 'Workspace could not be loaded', 500);
  if (!membership) return success(request, recordId ? { record: null, events: [] } : { records: [] });

  if (recordId) {
    const { data: record, error } = await supabase
      .from('debt_credit_records')
      .select('id,record_type,person_name,original_principal_minor,outstanding_minor,currency_code,description,opened_on,due_on,status,created_at,updated_at')
      .eq('workspace_id', membership.workspace_id)
      .eq('record_type', recordType)
      .eq('id', recordId)
      .maybeSingle();
    if (error) return apiError(request, 'INTERNAL_ERROR', 'Record could not be loaded', 500);
    if (!record) return success(request, { record: null, events: [] });
    if (!includeHistory) return success(request, { record, events: [] });
    const { data: events, error: eventError } = await supabase
      .from('debt_credit_events')
      .select('id,event_type,principal_minor,interest_minor,fees_minor,balance_after_minor,status_after,transaction_date,description')
      .eq('workspace_id', membership.workspace_id)
      .eq('obligation_id', recordId)
      .order('transaction_date', { ascending: true })
      .order('created_at', { ascending: true });
    if (eventError) return apiError(request, 'INTERNAL_ERROR', 'History could not be loaded', 500);
    return success(request, { record, events: events ?? [] });
  }

  let query = supabase
    .from('debt_credit_records')
    .select('id,record_type,person_name,original_principal_minor,outstanding_minor,currency_code,description,opened_on,due_on,status,created_at,updated_at')
    .eq('workspace_id', membership.workspace_id)
    .eq('record_type', recordType)
    .order('updated_at', { ascending: false });
  if (!includeSettled) query = query.gt('outstanding_minor', 0);
  if (search) query = query.ilike('person_name', `%${search.replace(/[%_,]/g, '')}%`);
  const { data: records, error } = await query.limit(200);
  if (error) return apiError(request, 'INTERNAL_ERROR', 'Records could not be loaded', 500);
  return success(request, { records: records ?? [] });
}

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, 'UNAUTHENTICATED', 'Authentication is required', 401);
  let body: unknown;
  try { body = await request.json(); } catch {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit request', 400);
  }
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit request', 400);
  }
  const value = body as Record<string, unknown>;
  const { supabase, membership, error: membershipError } = await getWorkspaceContext(userId);
  if (membershipError) return apiError(request, 'INTERNAL_ERROR', 'Workspace could not be loaded', 500);
  if (!membership) return apiError(request, 'CONFLICT', 'Complete workspace setup first', 409);
  if (!['owner', 'editor'].includes(membership.role)) {
    return apiError(request, 'FORBIDDEN', 'Workspace editor permission required', 403);
  }

  const workspaceId = value.workspace_id;
  if (typeof workspaceId !== 'string' || workspaceId !== membership.workspace_id) {
    return apiError(request, 'FORBIDDEN', 'Invalid workspace', 403);
  }
  const recordType = value.record_type;
  if (recordType !== 'debt' && recordType !== 'credit') {
    return apiError(request, 'VALIDATION_ERROR', 'Invalid record type', 400);
  }

  if (value.action === 'create') {
    const { person_name, amount, description, opened_on, due_on, draft_id } = value;
    if (
      typeof person_name !== 'string' || person_name.trim().length < 1 || person_name.length > 120 ||
      !validAmount(amount, true) ||
      (description !== undefined && (typeof description !== 'string' || description.length > 500)) ||
      !validDate(opened_on) ||
      (due_on !== null && due_on !== undefined && !validDate(due_on)) ||
      typeof draft_id !== 'string' || !UUID_PATTERN.test(draft_id)
    ) return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit details', 400);
    const { data, error } = await supabase.rpc('web_create_debt_credit', {
      p_workspace_id: workspaceId,
      p_record_type: recordType,
      p_person_name: person_name.trim(),
      p_amount: amount,
      p_description: typeof description === 'string' ? description.trim() : '',
      p_opened_on: opened_on,
      p_due_on: typeof due_on === 'string' ? due_on : null,
      p_idempotency_key: draft_id,
    });
    if (error) return apiError(request, 'CONFLICT', 'Debt or credit could not be recorded', 409);
    return success(request, data, 201);
  }

  if (value.action === 'settle') {
    const { obligation_id, principal_amount, interest_amount, fees_amount, event_date, draft_id } = value;
    if (
      typeof obligation_id !== 'string' || !UUID_PATTERN.test(obligation_id) ||
      !validAmount(principal_amount, true) || !validAmount(interest_amount, false) ||
      !validAmount(fees_amount, false) || !validDate(event_date) ||
      typeof draft_id !== 'string' || !UUID_PATTERN.test(draft_id)
    ) return apiError(request, 'VALIDATION_ERROR', 'Invalid settlement values', 400);
    const { data, error } = await supabase.rpc('web_settle_debt_credit', {
      p_workspace_id: workspaceId,
      p_obligation_id: obligation_id,
      p_principal_amount: principal_amount,
      p_interest_amount: interest_amount,
      p_fees_amount: fees_amount,
      p_event_date: event_date,
      p_idempotency_key: draft_id,
    });
    if (error) return apiError(request, 'CONFLICT', 'Repayment or collection could not be recorded', 409);
    return success(request, data, 201);
  }

  if (value.action === 'edit') {
    const { obligation_id, person_name, description, due_on } = value;
    if (
      typeof obligation_id !== 'string' || !UUID_PATTERN.test(obligation_id) ||
      typeof person_name !== 'string' || person_name.trim().length < 1 || person_name.length > 120 ||
      typeof description !== 'string' || description.length > 500 ||
      (due_on !== null && !validDate(due_on))
    ) return apiError(request, 'VALIDATION_ERROR', 'Invalid record details', 400);
    const { data, error } = await supabase.rpc('web_edit_debt_credit', {
      p_workspace_id: workspaceId,
      p_obligation_id: obligation_id,
      p_person_name: person_name.trim(),
      p_description: description.trim(),
      p_due_on: typeof due_on === 'string' ? due_on : null,
    });
    if (error) return apiError(request, 'CONFLICT', 'Record details could not be updated', 409);
    return success(request, { updated: data === true });
  }

  return apiError(request, 'VALIDATION_ERROR', 'Invalid debt or credit action', 400);
}