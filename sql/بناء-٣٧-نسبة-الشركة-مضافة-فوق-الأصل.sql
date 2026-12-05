-- ═══════════════════════════════════════════════════════════════════
-- بناء-٣٧ (5 ديسمبر 2026): نسبة الشركة مضافة فوق المبلغ الأصلي
-- ───────────────────────────────────────────────────────────────────
-- ما يفعله هذا الملف بالعربي:
--   كانت نسبة الشركة تُحسب من المبلغ المحصّل كله (220 × 10% = 22، فيبقى 198).
--   القاعدة الصحيحة: النسبة مضافة فوق الأصل، فتُستخرج من داخل المبلغ:
--     الأصل = (المحصّل − المبلغ الثابت) ÷ (1 + النسبة)
--     حصة الشركة = المحصّل − الأصل
--   أمثلة: 220 بنسبة 10% ← الأصل 200 والحصة 20.
--          1,350 بنسبة 10% + 250 ← الأصل 1,000 والحصة 350.
--   «مبلغ ثابت فقط» لا يتغير: الحصة = المبلغ الثابت (ولا تزيد على المحصّل).
--   المبلغ الثابت في «نسبة + مبلغ» يُؤخذ مرة واحدة للبند كله، لا مع كل دفعة.
--
-- يعيد كتابة ثلاث دوال بنفس أسمائها ومدخلاتها (لا جداول ولا أعمدة جديدة):
--   ١) qy_share_markup      (جديدة) القاعدة نفسها في مكان واحد
--   ٢) budget_item_company_profit  حصة الشركة في رصيد البند (فحص التجاوز)
--   ٣) qy_item_share               حصة الملحق حين يختار «نسبة البند»
--   ٤) qy_prj_share                حصة الملحق حين يكتب نسبة خاصة به
-- لا يغيّر أي حصة محفوظة سابقاً مع ملحق (تبقى كما سُجّلت).
-- يُشغَّل بعد بناء-٣٦. آمن للتشغيل أكثر من مرة.
-- ═══════════════════════════════════════════════════════════════════

-- ١) القاعدة الواحدة: النسبة مضافة فوق الأصل
create or replace function public.qy_share_markup(p_base numeric, p_mode text, p_pct numeric, p_fixed numeric)
returns numeric language sql immutable set search_path to 'public', 'pg_temp' as $$
  select public.qy_round3(case p_mode
    when 'percent' then greatest(0, coalesce(p_base,0)) * greatest(0, coalesce(p_pct,0)) / (100.0 + greatest(0, coalesce(p_pct,0)))
    when 'fixed'   then least(greatest(0, coalesce(p_base,0)), greatest(0, coalesce(p_fixed,0)))
    when 'both'    then least(greatest(0, coalesce(p_base,0)), greatest(0, coalesce(p_fixed,0)))
                      + greatest(0, coalesce(p_base,0) - greatest(0, coalesce(p_fixed,0))) * greatest(0, coalesce(p_pct,0)) / (100.0 + greatest(0, coalesce(p_pct,0)))
    else 0 end)
$$;

-- ٢) حصة الشركة في رصيد البند: الحصص المحفوظة مع الملاحق كما هي،
--    والباقي تُطبَّق عليه قاعدة البند على المجموع (فيُؤخذ الثابت مرة واحدة)
create or replace function public.budget_item_company_profit(p_item_id text)
returns numeric language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  select coalesce((select sum(br.share_amount) from public.budget_revenues br
                    where br.budget_item_id = p_item_id and br.share_amount is not null), 0)
       + coalesce((select public.qy_share_markup(
                      (select coalesce(sum(br.amount),0) from public.budget_revenues br
                        where br.budget_item_id = p_item_id and br.share_amount is null),
                      bi.profit_mode, bi.profit_percent, bi.profit_fixed)
                    from public.budget_items bi where bi.id = p_item_id), 0)
$$;

-- ٣) حصة الملحق بإعداد البند
create or replace function public.qy_item_share(p_item text, p_base numeric)
returns numeric language plpgsql stable security definer set search_path to 'public', 'pg_temp' as $$
declare bi public.budget_items%rowtype;
begin
  select * into bi from public.budget_items where id = p_item;
  if not found then return null; end if;
  if not public.can_see_company(bi.company_id) then
    raise exception 'ليست لديك صلاحية';
  end if;
  return public.qy_share_markup(p_base, bi.profit_mode, bi.profit_percent, bi.profit_fixed);
end
$$;

-- ٤) حصة الملحق بنسبة خاصة يكتبها المستخدم: مضافة فوق الأصل أيضاً
create or replace function public.qy_prj_share(p_item text, p_base numeric, p_mode text, p_val numeric)
returns numeric language sql stable security definer set search_path to 'public', 'pg_temp' as $$
  select case coalesce(p_mode,'item')
    when 'none'  then 0::numeric
    when 'pct'   then public.qy_share_markup(p_base, 'percent', least(100, greatest(0, coalesce(p_val,0))), 0)
    when 'fixed' then public.qy_share_markup(p_base, 'fixed', 0, p_val)
    else coalesce(public.qy_item_share(p_item, p_base), 0) end
$$;


-- تحقق سريع (يجب أن يظهر: 20.000 | 350.000 | 10.000 | 250.000)
select public.qy_share_markup(220,'percent',10,0)  as "220 بنسبة 10%",
       public.qy_share_markup(1350,'both',10,250) as "1350 بنسبة 10% + 250",
       public.qy_share_markup(210,'percent',5,0)  as "210 بنسبة 5%",
       public.qy_share_markup(1000,'fixed',0,250) as "ثابت 250";
