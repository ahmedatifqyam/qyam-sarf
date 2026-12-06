-- ═══════════════════════════════════════════════════════════════════
-- بناء-٣٩ (6 ديسمبر 2026): نوع ملحق جديد «اشتراكات نقداً» في المشاريع
-- ───────────────────────────────────────────────────────────────────
-- ما يفعله هذا الملف بالعربي:
--   اشتراك دفعه مشارك نقداً (مثل 150 أثناء الرحلة) يُسجَّل دخلاً للمشروع:
--   يدخل المحصّل والمتاح للصرف ويُقيَّد في الدفتر فوراً، ولا يغيّر قيمة المشروع
--   ولا يحتاج فاتورة (كان لا يوجد له نوع، فسُجّل «ملحقاً موثّقاً» فزادت القيمة خطأً).
--   ١) يسمح جدول الملاحق بالنوع الجديد cash_sub.
--   ٢) دالة qy_prj_cashsub_add لتسجيله (للمالية ومدير النظام)، بحصة الشركة كبقية ملاحق الدخل.
--   إلغاؤه بالدالة العامة لإلغاء ملاحق الدخل (يعكس قيده ولا يحذفه).
-- يُشغَّل بعد بناء-٣٨. آمن للتشغيل أكثر من مرة.
-- ═══════════════════════════════════════════════════════════════════

alter table public.prj_addenda drop constraint if exists prj_addenda_kind_check;
alter table public.prj_addenda add constraint prj_addenda_kind_check
  check (kind = any (array['doc','support','transfer','gateway','cash_sub']));

create or replace function public.qy_prj_cashsub_add(p_project uuid, p_date date, p_amount numeric, p_payer text, p_phone text,
                                                     p_file_path text, p_file_name text, p_desc text, p_share_mode text, p_share_value numeric)
returns uuid language plpgsql security definer set search_path to 'public', 'pg_temp' as $$
declare p public.projects := public.qy_prj_income_check(p_project); v_id uuid; v_amt numeric := public.qy_round3(p_amount); v_share numeric;
begin
  if v_amt is null or v_amt <= 0 then raise exception 'اكتب المبلغ'; end if;
  if coalesce(trim(p_payer),'') = '' then raise exception 'اكتب اسم المشترك'; end if;
  v_share := public.qy_prj_share(p.budget_item_id, v_amt, p_share_mode, p_share_value);
  perform set_config('qy.prj_add', '1', true);
  insert into public.prj_addenda(company_id, project_id, kind, entry_date, description, amount, share_mode, share_value, share_amount, status,
                                 donor_name, donor_phone, method, file_path, file_name)
  values (p.company_id, p.id, 'cash_sub', coalesce(p_date, current_date), nullif(trim(coalesce(p_desc,'')),''), v_amt, coalesce(p_share_mode,'item'), coalesce(p_share_value,0), v_share, 'posted',
          trim(p_payer), nullif(trim(coalesce(p_phone,'')),''), 'cash', p_file_path, p_file_name)
  returning id into v_id;
  perform set_config('qy.prj_add', '0', true);
  perform public.qy_prj_post_income(v_id, v_amt, 'اشتراك نقدي للمشروع «' || p.name || '» من ' || trim(p_payer) || coalesce(' — ' || nullif(trim(coalesce(p_desc,'')),''), ''), 'cash');
  return v_id;
end $$;
revoke execute on function public.qy_prj_cashsub_add(uuid, date, numeric, text, text, text, text, text, text, numeric) from anon;

-- ───────────────────────────────────────────────────────────────────
-- ٣) حصة ملحق الدخل «كنسبة البند» تُحسب بالزيادة فقط: المبلغ الثابت يُؤخذ مرة واحدة للمشروع كله.
--    الحصة = قاعدة البند على (المحصّل قبله + الملحق) − قاعدة البند على (المحصّل قبله).
--    مثال: مشروع 10% + 250 محصّله 15,000 ← اشتراك 150 حصته 13.636 لا 150.
--    (كانت الدالة تطبّق قاعدة البند على الملحق وحده، فيُؤخذ الثابت مع كل ملحق.)
create or replace function public.qy_item_share(p_item text, p_base numeric)
returns numeric language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare bi public.budget_items%rowtype; prev numeric;
begin
  select * into bi from public.budget_items where id = p_item;
  if not found then return null; end if;
  if not public.can_see_company(bi.company_id) then
    raise exception 'ليست لديك صلاحية';
  end if;
  select coalesce(sum(amount),0) into prev from public.budget_revenues where budget_item_id = p_item;
  return public.qy_round3(greatest(0,
           public.qy_share_markup(prev + greatest(0, coalesce(p_base,0)), bi.profit_mode, bi.profit_percent, bi.profit_fixed)
         - public.qy_share_markup(prev, bi.profit_mode, bi.profit_percent, bi.profit_fixed)));
end
$$;
