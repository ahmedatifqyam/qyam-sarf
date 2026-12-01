// يُحدَّد الثيم (نهاري/ليلي/ذهبي/تركواز/أزرق ملكي/أخضر زمردي/عنابي/رمادي أنيق/وردي/بنفسجي/موف) ويُطبَّق على <html> قبل رسم الصفحة لتفادي وميض لون خاطئ.
// ملف خارجي منفصل بسبب سياسة CSP (لا سكربتات inline).
// ملاحظة: هذا تطبيق أولي سريع من localStorage فقط (قبل أي اتصال بالخادم)؛ لو كان
// للحساب ثيم محفوظ مختلف في قاعدة البيانات، يُستبدَل به بعد تسجيل الدخول (applyUserTheme في app.js).
(function(){
  try{
    var VALID = ['light','dark','gold','teal','royal','emerald','maroon','slate','rose','lavender','mauve'];
    var t = localStorage.getItem('qayam_theme');
    if(VALID.indexOf(t)===-1){
      t = (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) ? 'dark' : 'light';
    }
    document.documentElement.setAttribute('data-theme', t);
  }catch(e){}
})();
