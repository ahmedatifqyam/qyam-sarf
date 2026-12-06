-- ═══════════════════════════════════════════════════════════════════
-- بناء-٤٠ (6 ديسمبر 2026): تعديل ملاحق الدخل، وحذف الملحق الملغى نهائياً لمدير النظام
-- ───────────────────────────────────────────────────────────────────
-- ما يفعله هذا الملف بالعربي:
--   ١) دالة qy_prj_income_edit لتعديل ملحق دخل مسجّل (اشتراكات نقداً، دعم، اشتراكات بوابة، تحويل مباشر)
--      للمالية ومدير النظام: التاريخ والبيان والدافع وهاتفه والملف وحصة الشركة،
--      والمبلغ في الاشتراك النقدي والدعم فقط. عند تغيير المبلغ أو التاريخ يُعكس قيد الدخل القديم
--      في الدفتر ويُسجَّل قيد جديد. الملحق القادم من طلب صرف لا يُعدَّل هنا.
--      حصة «كنسبة البند» تُحسب بالزيادة على المحصّل قبل هذا الملحق (دون الملحق نفسه).
--   ٢) حارس الملاحق: الملحق الملغى (أي نوع) يحذفه نهائياً مدير النظام فقط، كالفواتير الملغاة.
--      قيود الدفتر وعكسها تبقى كما هي. الموثّق بانتظار الموافقة أو المرفوض يُحذف كما كان.
-- يُشغَّل بعد بناء-٣٩. آمن للتشغيل أكثر من مرة.
-- ═══════════════════════════════════════════════════════════════════

create or replace function public.qy_prj_income_edit(p_id uuid, p_date date, p_amount numeric, p_desc text, p_payer text, p_phone text,
                                                     p_file_path text, p_file_name text, p_share_mode text, p_share_value numeric)
returns void language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare a public.prj_addenda; p public.projects; bi public.budget_items; v_amt numeric; v_net numeric; v_share numeric; prev numeric;
        v_date date; v_desc text; t public.transactions; me text := public.qy_me(); nm text; repost boolean; rdesc text; v_mode text;
begin
  select * into a from public.prj_addenda where id = p_id for update;
  if a.id is null then raise exception 'الملحق غير موجود'; end if;
  if not (public.is_finance() and public.can_see_company(a.company_id)) then raise exception 'تعديل ملاحق الدخل للمالية ومدير النظام فقط'; end if;
  if a.kind = 'doc' then raise exception 'الملحق الموثّق يُعدَّل من زره'; end if;
  if a.status <> 'posted' then raise exception 'الملحق ملغى'; end if;
  if a.request_id is not null then raise exception 'هذا التحويل جاء بطلب صرف؛ يُعدَّل من الطلب نفسه'; end if;
  v_mode := coalesce(p_share_mode, a.share_mode);
  if v_mode not in ('item','none','pct','fixed') then raise exception 'اختر حصة الشركة'; end if;
  if v_mode = 'pct' and (coalesce(p_share_value,0) <= 0 or p_share_value > 100) then raise exception 'اكتب النسبة بين 0 و100'; end if;
  if v_mode = 'fixed' and coalesce(p_share_value,0) <= 0 then raise exception 'اكتب مبلغ الحصة'; end if;
  select * into p from public.projects where id = a.project_id;
  select * into bi from public.budget_items where id = p.budget_item_id;
  v_amt := case when a.kind in ('support','cash_sub') then public.qy_round3(coalesce(p_amount, a.amount)) else a.amount end;
  if v_amt is null or v_amt <= 0 then raise exception 'اكتب المبلغ'; end if;
  if a.kind in ('support','cash_sub') and coalesce(trim(coalesce(p_payer, a.donor_name)),'') = '' then raise exception 'اكتب اسم الدافع'; end if;
  v_date := coalesce(p_date, a.entry_date);
  v_net := public.qy_round3(v_amt - coalesce(a.gateway_fee,0));
  -- الحصة: «كنسبة البند» بالزيادة على المحصّل قبل هذا الملحق (دون إيراده نفسه)
  if v_mode = 'item' then
    select coalesce(sum(amount),0) into prev from public.budget_revenues where budget_item_id = p.budget_item_id and id is distinct from a.revenue_id;
    v_share := public.qy_round3(greatest(0, public.qy_share_markup(prev + v_net, bi.profit_mode, bi.profit_percent, bi.profit_fixed)
                                          - public.qy_share_markup(prev, bi.profit_mode, bi.profit_percent, bi.profit_fixed)));
  else
    v_share := public.qy_prj_share(p.budget_item_id, v_net, v_mode, p_share_value);
  end if;
  v_desc := nullif(trim(coalesce(p_desc, a.description, '')),'');
  repost := (v_amt <> a.amount) or (v_date <> a.entry_date);
  perform set_config('qy.prj_add', '1', true);
  update public.prj_addenda set entry_date = v_date, amount = v_amt, description = v_desc,
         donor_name = case when kind in ('support','cash_sub') then trim(coalesce(p_payer, donor_name)) else donor_name end,
         donor_phone = case when kind in ('support','cash_sub') then nullif(trim(coalesce(p_phone, donor_phone, '')),'') else donor_phone end,
         file_path = coalesce(p_file_path, file_path), file_name = coalesce(p_file_name, file_name),
         share_mode = v_mode, share_value = coalesce(p_share_value, 0), share_amount = v_share
   where id = a.id;
  perform set_config('qy.prj_add', '0', true);
  select * into a from public.prj_addenda where id = p_id;
  rdesc := case a.kind
             when 'cash_sub' then 'اشتراك نقدي للمشروع «' || p.name || '» من ' || a.donor_name || coalesce(' — ' || a.description, '')
             when 'support'  then 'دعم للمشروع «' || p.name || '» من ' || a.donor_name || coalesce(' — ' || a.description, '')
             else (select description from public.budget_revenues where id = a.revenue_id) end;
  if repost then
    select name into nm from public.users where id = me;
    for t in select * from public.transactions x where x.source_type = 'revenue' and x.source_id = a.revenue_id
              and x.reverses_id is null and not exists (select 1 from public.transactions z where z.reverses_id = x.id)
    loop
      insert into public.transactions(company_id, center_id, tx_date, direction, amount, budget_item_id, beneficiary, description, source_type, source_id, reverses_id, note, created_by_id, created_by)
      values (t.company_id, t.center_id, current_date, 'out', t.amount, t.budget_item_id, t.beneficiary, 'عكس: ' || t.description, t.source_type, t.source_id, t.id, 'تعديل ملحق ' || 'م' || a.seq, me, coalesce(nm,''));
    end loop;
    delete from public.budget_revenues where id = a.revenue_id;
    perform public.qy_prj_post_income(a.id, v_net, coalesce(rdesc, 'ملحق مشروع'), coalesce(a.method, case when a.kind='gateway' then 'payment_link' else null end));
  else
    update public.budget_revenues set share_amount = v_share, description = coalesce(rdesc, description) where id = a.revenue_id;
  end if;
end $$;
revoke execute on function public.qy_prj_income_edit(uuid, date, numeric, text, text, text, text, text, text, numeric) from anon;

create or replace function public.qy_prj_add_guard()
returns trigger language plpgsql security definer set search_path to 'public', 'pg_temp' as $function$
begin
  if current_setting('qy.prj_add', true) = '1' then return coalesce(new, old); end if;
  if tg_op = 'DELETE' then
    if old.status = 'cancelled' then
      if not public.is_admin() then raise exception 'الحذف النهائي للملحق الملغى لمدير النظام فقط'; end if;
      if exists (select 1 from public.prj_invoices i where i.addendum_id = old.id) then raise exception 'على الملحق فواتير (ولو ملغاة)؛ احذفها أولاً'; end if;
      return old;
    end if;
    if old.kind <> 'doc' or old.status = 'approved' then raise exception 'لا يُحذف هذا الملحق؛ ألغِه بزر «إلغاء» مع السبب'; end if;
    if exists (select 1 from public.prj_invoices i where i.addendum_id = old.id and i.status <> 'cancelled') then raise exception 'على الملحق فواتير؛ ألغِها أولاً'; end if;
    return old;
  end if;
  if new.kind <> 'doc' then raise exception 'ملاحق الدخل تُسجَّل من أزرارها في صفحة المشروع'; end if;
  if tg_op = 'UPDATE' then
    if new.project_id <> old.project_id or new.kind <> old.kind or new.seq <> old.seq then raise exception 'لا يتغيّر مشروع الملحق ولا نوعه ولا رقمه'; end if;
    if old.status = 'cancelled' then raise exception 'الملحق ملغى'; end if;
    if new.status = 'cancelled' and exists (select 1 from public.prj_invoices i where i.addendum_id = old.id and i.status <> 'cancelled') then
      raise exception 'على الملحق فواتير؛ ألغِها أولاً'; end if;
  end if;
  if new.change_type = 'increase' and new.amount < 0 then new.amount := -new.amount; end if;
  if new.change_type = 'decrease' and new.amount > 0 then new.amount := -new.amount; end if;
  if new.change_type = 'extend' then new.amount := coalesce(new.amount, 0); end if;
  return new;
end $function$;
