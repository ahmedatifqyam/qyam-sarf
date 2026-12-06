-- ═══════════════════════════════════════════════════════════════════
-- بناء-41 (6 ديسمبر 2026): أرقام غربية (0-9) في رسائل قاعدة البيانات بدل الأرقام الهندية
-- ───────────────────────────────────────────────────────────────────
-- ما يفعله هذا الملف بالعربي:
--   ثلاث رسائل خطأ كانت بأرقام هندية: «مسار طويل جداً (٢٠ خطوة فأكثر)» و«كلمة المرور يجب ألا تقل عن ٦ خانات» (في دالتين).
--   يعيد إنشاء هذه الدوال نفسها بنصها الحالي بعد تحويل كل رقم هندي إلى غربي، ولا يغيّر شيئاً غير ذلك.
--   القاعدة الدائمة: كل الأرقام في النظام غربية.
-- يُشغَّل بعد بناء-40. آمن للتشغيل أكثر من مرة.
-- (ابتداءً من هذا الجزء تُرقَّم الملفات بأرقام غربية: بناء-41، بناء-42…)
-- ═══════════════════════════════════════════════════════════════════
do $$
declare f record; def text;
begin
  for f in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('qy_decision_chain','admin_create_user','admin_set_password')
  loop
    def := pg_get_functiondef(f.oid);
    if def ~ '[٠-٩]' then
      def := translate(def, '٠١٢٣٤٥٦٧٨٩', '0123456789');
      execute def;
    end if;
  end loop;
end $$;
select p.proname, regexp_replace(p.prosrc, '--[^\n]*', '', 'g') ~ '[٠-٩]' as still_has_indic
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname in ('qy_decision_chain','admin_create_user','admin_set_password');
