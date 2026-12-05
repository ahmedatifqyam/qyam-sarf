-- ═══════════════════════════════════════════════════════════════════
-- بناء-٣٨ (5 ديسمبر 2026): تحويل مبلغ المشروع إلى مركز — مباشر أو بطلب صرف،
--                        وحصة الشركة تُكتب نسبة أو مبلغاً
-- ───────────────────────────────────────────────────────────────────
-- ما يفعله هذا الملف بالعربي:
--   ١) إعداد للشركة «تحويل مبلغ المشروع للمركز»: بطلب صرف (كما كان، الافتراضي) أو مباشر.
--   ٢) جدول «تحويلات المشاريع للمراكز» للتحويل المباشر: يسجّله المحاسب أو المدير المالي
--      أو مدير النظام من صفحة المشروع، فيدخل الصافي دفتر المركز فوراً ويخرج المبلغ من بند المشروع.
--   ٣) حصة الشركة في التحويل (المباشر وبطلب صرف) تُكتب «نسبة % من المبلغ» أو «مبلغ»،
--      مثل: 2,000 بنسبة 10% ← حصة 200 وصافٍ للمركز 1,800، أو مبلغ 200 بالنتيجة نفسها.
--      إن لم تُكتب في طلب الصرف تؤخذ نسبة دعم المركز المعتادة كما كان.
--   ٤) تصحيح الحصة بعد التسجيل (للمالية ومدير النظام): يتعدل قيد دفتر المركز معها.
--   ٥) إلغاء التحويل المباشر بقيد عاكس، ولا يُحذف قيد الدفتر من دفتر المركز مباشرة.
--   السجلات القديمة لا تتغير.
-- يُشغَّل بعد بناء-٣٧. آمن للتشغيل أكثر من مرة.
-- ═══════════════════════════════════════════════════════════════════

-- ١) إعداد الشركة
alter table public.companies add column if not exists prj_center_transfer_mode text not null default 'request';
do $$ begin
  alter table public.companies add constraint companies_prj_center_transfer_mode_chk check (prj_center_transfer_mode in ('request','direct'));
exception when duplicate_object then null; end $$;

-- ٢) حصة الشركة في طلب التحويل للمركز
alter table public.requests add column if not exists route_share_mode text;
alter table public.requests add column if not exists route_share_value numeric;
do $$ begin
  alter table public.requests add constraint requests_route_share_chk
    check ((route_share_mode is null and route_share_value is null)
        or (route_share_mode in ('pct','amount') and route_share_value >= 0 and (route_share_mode <> 'pct' or route_share_value <= 100)));
exception when duplicate_object then null; end $$;

-- حساب الحصة من المبلغ: نسبة من المبلغ نفسه، أو مبلغ لا يزيد عليه
create or replace function public.qy_route_share_calc(p_gross numeric, p_mode text, p_value numeric, out pct numeric, out share numeric)
language plpgsql immutable set search_path to 'public', 'pg_temp' as $$
declare g numeric := greatest(0, coalesce(p_gross,0)); v numeric := greatest(0, coalesce(p_value,0));
begin
  if p_mode = 'amount' then
    share := public.qy_round3(least(g, v));
    pct := case when g > 0 then round(share * 100 / g, 2) else 0 end;
  else
    pct := least(100, v);
    share := public.qy_round3(g * pct / 100);
  end if;
end $$;

-- من يغيّر حصة طلب التحويل: صاحبه ما دام الطلب مفتوحاً للتعديل، أو المالية ومدير النظام
create or replace function public.qy_route_share_guard()
returns trigger language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
  if auth.uid() is null or public.qy_mode() = 'off' or current_setting('qy.sys', true) = '1' then return new; end if;
  if (new.route_share_mode, new.route_share_value) is distinct from (old.route_share_mode, old.route_share_value)
     and not (public.is_finance()
              or (old.created_by_id = public.qy_me() and public.qy_content_open(old.id, old.status))) then
    perform public.qy_deny('req_route_share', old.id, 'حصة الشركة في التحويل يغيّرها صاحب الطلب قبل اعتماده، وبعده المالية أو مدير النظام');
  end if;
  return new;
end $$;
drop trigger if exists qy_route_share_guard_t on public.requests;
create trigger qy_route_share_guard_t before update of route_share_mode, route_share_value on public.requests
  for each row execute function public.qy_route_share_guard();

-- ٣) عند اكتمال صرف طلب التحويل: الحصة كما كُتبت في الطلب، وإلا نسبة دعم المركز
create or replace function public.qy_route_income()
returns trigger language plpgsql security definer set search_path to 'public', 'pg_temp' as $function$
declare v_pct numeric; v_share numeric; t public.projects; f public.projects; v_id uuid; v_amt numeric; c record;
begin
  if new.status = 'completed' and old.status is distinct from 'completed' and new.amount_route in ('center','revenue') and new.route_center_id is not null
     and not exists (select 1 from public.center_ledger where request_id = new.id and not voided) then
    if new.amount_route = 'center' and new.route_share_mode is not null then
      select * into c from public.qy_route_share_calc(coalesce(new.total_amount,0), new.route_share_mode, new.route_share_value);
      v_pct := c.pct; v_share := c.share;
    else
      v_pct := case when new.amount_route = 'center' then public.qy_center_pct(new.route_center_id, true) else 0 end;
      v_share := public.qy_round3(coalesce(new.total_amount,0) * v_pct / 100);
    end if;
    insert into public.center_ledger(company_id, center_id, kind, entry_date, gross, company_pct, company_share, net, purpose, note, source, request_id, created_by)
    values (new.company_id, new.route_center_id, case when new.amount_route = 'center' then 'support' else 'manual' end, current_date,
            coalesce(new.total_amount,0), v_pct, v_share, public.qy_round3(coalesce(new.total_amount,0) - v_share),
            'من الطلب '||coalesce(new.number,new.id), case when new.amount_route = 'revenue' then 'إيراد يدوي عبر الطلب' else 'دعم' end, 'request', new.id, public.qy_me());
  end if;
  if new.status = 'completed' and old.status is distinct from 'completed' and new.amount_route = 'project' and new.route_project_id is not null
     and not exists (select 1 from public.prj_addenda where request_id = new.id and status = 'posted') then
    select * into t from public.projects where id = new.route_project_id;
    select * into f from public.projects where budget_item_id = new.budget_item_id order by created_at limit 1;
    v_amt := public.qy_round3(coalesce(new.total_amount,0));
    if t.id is not null and t.budget_item_id is not null and v_amt > 0 then
      v_share := public.qy_prj_share(t.budget_item_id, v_amt, 'item', 0);
      perform set_config('qy.prj_add', '1', true);
      insert into public.prj_addenda(company_id, project_id, kind, entry_date, description, amount, share_mode, share_value, share_amount, status, from_project_id, request_id)
      values (t.company_id, t.id, 'transfer', current_date, coalesce(new.reason, 'تحويل بطلب صرف'), v_amt, 'item', 0, v_share, 'posted', f.id, new.id)
      returning id into v_id;
      perform set_config('qy.prj_add', '0', true);
      perform public.qy_prj_post_income(v_id, v_amt, 'تحويل من ' || coalesce('المشروع «' || f.name || '»', 'بند آخر') || ' بالطلب ' || coalesce(new.number, new.id), 'transfer');
    end if;
  end if;
  return new;
end $function$;

-- تصحيح حصة طلب التحويل (قبل الصرف أو بعده) — للمالية ومدير النظام
create or replace function public.qy_route_share_set(p_req text, p_mode text, p_value numeric)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare r public.requests%rowtype; c record; me text := public.qy_me(); nm text; n int;
begin
  select * into r from public.requests where id = p_req for update;
  if not found then raise exception 'الطلب غير موجود'; end if;
  if not (public.is_finance() and public.can_see_company(r.company_id)) then raise exception 'تصحيح حصة الشركة للمالية ومدير النظام فقط'; end if;
  if r.amount_route <> 'center' then raise exception 'هذا ليس طلب تحويل لمركز'; end if;
  if coalesce(r.is_cancelled,false) then raise exception 'الطلب مُبطل'; end if;
  if p_mode not in ('pct','amount') or p_value is null or p_value < 0 or (p_mode = 'pct' and p_value > 100) then raise exception 'اكتب نسبة بين 0 و100 أو مبلغاً'; end if;
  select * into c from public.qy_route_share_calc(coalesce(r.total_amount,0), p_mode, p_value);
  perform set_config('qy.sys', '1', true);
  update public.requests set route_share_mode = p_mode, route_share_value = p_value where id = r.id;
  perform set_config('qy.sys', '0', true);
  update public.center_ledger set company_pct = c.pct, company_share = c.share, net = public.qy_round3(gross - c.share)
   where request_id = r.id and not voided;
  get diagnostics n = row_count;
  select name into nm from public.users where id = me;
  insert into public.request_history(request_id, step, actor, user_id, action, note, time)
  values (r.id, r.status, coalesce(nm,''), me, 'تعديل حصة الشركة',
          'الحصة ' || to_char(c.share,'FM999,999,990.000') || ' (' || c.pct || '%)' || case when n > 0 then ' — وعُدّل قيد دفتر المركز' else '' end,
          to_char(now() at time zone 'Asia/Kuwait','DD-MM-YYYY HH24:MI'));
end $$;

-- ٤) التحويل المباشر من المشروع إلى المركز
create table if not exists public.prj_center_transfers (
  id uuid primary key default gen_random_uuid(),
  company_id text not null references public.companies(id),
  project_id uuid not null references public.projects(id),
  center_id text not null references public.centers(id),
  entry_date date not null default current_date,
  amount numeric not null check (amount > 0),
  share_mode text not null check (share_mode in ('pct','amount')),
  share_value numeric not null default 0 check (share_value >= 0),
  share_pct numeric not null default 0,
  share_amount numeric not null default 0,
  net numeric not null default 0,
  reason text,
  status text not null default 'posted' check (status in ('posted','cancelled')),
  ledger_id bigint,
  out_tx_id uuid,
  created_by text, created_by_name text, created_at timestamptz not null default now(),
  cancelled_by text, cancelled_at timestamptz, cancel_reason text
);
create index if not exists prj_center_transfers_project_idx on public.prj_center_transfers(project_id);
create index if not exists prj_center_transfers_company_idx on public.prj_center_transfers(company_id);
alter table public.prj_center_transfers enable row level security;
drop policy if exists prj_ctr_sel on public.prj_center_transfers;
create policy prj_ctr_sel on public.prj_center_transfers for select using (public.qy_prj_can_read(company_id));
revoke insert, update, delete, truncate on public.prj_center_transfers from anon, authenticated;
grant select on public.prj_center_transfers to authenticated;

-- قيد دفتر المركز القادم من تحويل مباشر لا يُحذف ولا يُسترجع من الدفتر: يُلغى التحويل من صفحة المشروع
create or replace function public.qy_prj_ctr_ledger_guard()
returns trigger language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
begin
  if old.source = 'prj_transfer' and current_setting('qy.prj_ctr', true) is distinct from '1'
     and ((new.voided is distinct from old.voided) or (new.gross, new.company_share, new.net, new.center_id) is distinct from (old.gross, old.company_share, old.net, old.center_id)) then
    raise exception 'هذه الحركة تحويل من مشروع؛ تُعدَّل حصتها أو تُلغى من صفحة المشروع';
  end if;
  return new;
end $$;
drop trigger if exists qy_prj_ctr_ledger_guard_t on public.center_ledger;
create trigger qy_prj_ctr_ledger_guard_t before update on public.center_ledger
  for each row execute function public.qy_prj_ctr_ledger_guard();

create or replace function public.qy_prj_center_transfer(p_project uuid, p_amount numeric, p_date date, p_reason text, p_mode text, p_value numeric)
returns uuid language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare p public.projects := public.qy_prj_income_check(p_project); v_mode text; v_amt numeric := public.qy_round3(p_amount);
        c record; me text := public.qy_me(); nm text; cn text; v_id uuid := gen_random_uuid(); v_led bigint; v_tx uuid; v_date date := coalesce(p_date, current_date);
begin
  select prj_center_transfer_mode into v_mode from public.companies where id = p.company_id;
  if coalesce(v_mode,'request') <> 'direct' then raise exception 'إعداد الشركة: التحويل للمركز بطلب صرف يمر بمسار الاعتماد'; end if;
  if p.amount_route <> 'center' or p.route_center_id is null then raise exception 'مسار هذا المشروع ليس «تحويل لمركز»'; end if;
  if v_amt is null or v_amt <= 0 then raise exception 'اكتب المبلغ'; end if;
  if p_mode not in ('pct','amount') or p_value is null or p_value < 0 or (p_mode = 'pct' and p_value > 100) then raise exception 'اكتب حصة الشركة: نسبة بين 0 و100 أو مبلغاً'; end if;
  select * into c from public.qy_route_share_calc(v_amt, p_mode, p_value);
  select name into nm from public.users where id = me;
  select name into cn from public.centers where id = p.route_center_id;
  perform set_config('qy.prj_ctr', '1', true);
  insert into public.center_ledger(company_id, center_id, kind, entry_date, gross, company_pct, company_share, net, purpose, note, source, project_id, created_by)
  values (p.company_id, p.route_center_id, 'support', v_date, v_amt, c.pct, c.share, public.qy_round3(v_amt - c.share),
          'من المشروع «' || p.name || '»', coalesce(nullif(trim(coalesce(p_reason,'')),''), 'دعم'), 'prj_transfer', p.id, me)
  returning id into v_led;
  insert into public.transactions(company_id, tx_date, direction, amount, budget_item_id, beneficiary, description, source_type, source_id, note, created_by_id, created_by)
  values (p.company_id, v_date, 'out', v_amt, p.budget_item_id, coalesce(cn,''), 'تحويل إلى «' || coalesce(cn,'') || '»' || coalesce(' — ' || nullif(trim(coalesce(p_reason,'')),''), ''),
          'manual', v_id::text, 'تحويل مشروع إلى مركز', me, coalesce(nm,''))
  returning id into v_tx;
  insert into public.prj_center_transfers(id, company_id, project_id, center_id, entry_date, amount, share_mode, share_value, share_pct, share_amount, net, reason, ledger_id, out_tx_id, created_by, created_by_name)
  values (v_id, p.company_id, p.id, p.route_center_id, v_date, v_amt, p_mode, p_value, c.pct, c.share, public.qy_round3(v_amt - c.share),
          nullif(trim(coalesce(p_reason,'')),''), v_led, v_tx, me, nm);
  perform set_config('qy.prj_ctr', '0', true);
  return v_id;
end $$;

create or replace function public.qy_prj_center_transfer_share(p_id uuid, p_mode text, p_value numeric)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare t public.prj_center_transfers%rowtype; c record;
begin
  select * into t from public.prj_center_transfers where id = p_id for update;
  if not found then raise exception 'التحويل غير موجود'; end if;
  if not (public.is_finance() and public.can_see_company(t.company_id)) then raise exception 'للمالية ومدير النظام فقط'; end if;
  if t.status <> 'posted' then raise exception 'التحويل ملغى'; end if;
  if p_mode not in ('pct','amount') or p_value is null or p_value < 0 or (p_mode = 'pct' and p_value > 100) then raise exception 'اكتب نسبة بين 0 و100 أو مبلغاً'; end if;
  select * into c from public.qy_route_share_calc(t.amount, p_mode, p_value);
  update public.prj_center_transfers set share_mode = p_mode, share_value = p_value, share_pct = c.pct, share_amount = c.share, net = public.qy_round3(amount - c.share) where id = t.id;
  perform set_config('qy.prj_ctr', '1', true);
  update public.center_ledger set company_pct = c.pct, company_share = c.share, net = public.qy_round3(gross - c.share) where id = t.ledger_id;
  perform set_config('qy.prj_ctr', '0', true);
end $$;

create or replace function public.qy_prj_center_transfer_cancel(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare t public.prj_center_transfers%rowtype; x public.transactions%rowtype; me text := public.qy_me(); nm text;
begin
  select * into t from public.prj_center_transfers where id = p_id for update;
  if not found then raise exception 'التحويل غير موجود'; end if;
  if not (public.is_finance() and public.can_see_company(t.company_id)) then raise exception 'للمالية ومدير النظام فقط'; end if;
  if t.status <> 'posted' then raise exception 'التحويل ملغى من قبل'; end if;
  if length(trim(coalesce(p_reason,''))) = 0 then raise exception 'اكتب سبب الإلغاء'; end if;
  select name into nm from public.users where id = me;
  perform set_config('qy.prj_ctr', '1', true);
  update public.center_ledger set voided = true, voided_by = me, voided_at = now(), void_reason = 'إلغاء تحويل من مشروع — ' || trim(p_reason) where id = t.ledger_id;
  perform set_config('qy.prj_ctr', '0', true);
  select * into x from public.transactions where id = t.out_tx_id;
  if found and not exists (select 1 from public.transactions z where z.reverses_id = x.id) then
    insert into public.transactions(company_id, center_id, tx_date, direction, amount, budget_item_id, beneficiary, description, source_type, source_id, reverses_id, note, created_by_id, created_by)
    values (x.company_id, x.center_id, current_date, 'in', x.amount, x.budget_item_id, x.beneficiary, 'عكس: ' || x.description, x.source_type, x.source_id, x.id,
            'إلغاء تحويل مشروع إلى مركز — ' || trim(p_reason), me, coalesce(nm,''));
  end if;
  update public.prj_center_transfers set status = 'cancelled', cancelled_by = me, cancelled_at = now(), cancel_reason = trim(p_reason) where id = t.id;
end $$;

revoke execute on function public.qy_prj_center_transfer(uuid, numeric, date, text, text, numeric) from anon;
revoke execute on function public.qy_prj_center_transfer_share(uuid, text, numeric) from anon;
revoke execute on function public.qy_prj_center_transfer_cancel(uuid, text) from anon;
revoke execute on function public.qy_route_share_set(text, text, numeric) from anon;

-- تحقق سريع (يجب أن يظهر: 10.00 | 200.000 | 10.00 | 200.000)
select (public.qy_route_share_calc(2000,'pct',10)).pct, (public.qy_route_share_calc(2000,'pct',10)).share,
       (public.qy_route_share_calc(2000,'amount',200)).pct, (public.qy_route_share_calc(2000,'amount',200)).share;
