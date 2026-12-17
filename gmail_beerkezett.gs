/**
 * Éjjeli Járat – Beérkezett: a support Gmail hibás / ötletes leveleinek továbbítása az Irányítópultra.
 *
 * Telepítés (a ejjelijarat.support@gmail.com fiókkal bejelentkezve):
 *  1. script.google.com → Új projekt → ide másold be ezt az egészet → Mentés.
 *  2. Projektbeállítások (fogaskerék) → Szkripttulajdonságok → Tulajdonság hozzáadása:
 *       név: INBOX_SECRET   érték: ugyanaz, amit a Supabase-ben megadtál
 *  3. Fent válaszd ki a "gyujt" függvényt → Futtatás → engedélyezd a Gmail-hozzáférést (egyszer kell).
 *  4. Bal oldalt Eseményindítók (óra ikon) → Eseményindító hozzáadása:
 *       függvény: gyujt · esemény forrása: Időalapú · típus: Percidőzítő · Minden 10 percben → Mentés.
 *
 * Csak azokat a leveleket küldi, amelyekben szerepel: hiba, bug, ötlet (otlet).
 * A játék saját "új visszajelzés" értesítőit kihagyja (azok már amúgy is ott vannak az Irányítópulton).
 * Amit elküldött, arra "ej-beerkezett" címkét tesz, így semmit nem küld kétszer.
 */
const ENDPOINT = 'https://nvkycpwxsnyozxzjkfrs.supabase.co/functions/v1/beerkezett';
const LABEL = 'ej-beerkezett';
const QUERY = 'in:inbox newer_than:7d -label:' + LABEL + ' -from:noreply@nightlinebudapest.com (hiba OR bug OR ötlet OR otlet OR "hibát" OR "hibák")';

function gyujt() {
  const secret = PropertiesService.getScriptProperties().getProperty('INBOX_SECRET');
  if (!secret) throw new Error('Hiányzik az INBOX_SECRET szkripttulajdonság (Projektbeállítások).');
  const me = Session.getActiveUser().getEmail().toLowerCase();
  const label = GmailApp.getUserLabelByName(LABEL) || GmailApp.createLabel(LABEL);
  const threads = GmailApp.search(QUERY, 0, 30);
  if (!threads.length) return;

  const items = [];
  threads.forEach(function (t) {
    t.getMessages().forEach(function (m) {
      const from = m.getFrom();
      if (me && from.toLowerCase().indexOf(me) >= 0) return;   // a saját válaszaidat nem
      items.push({
        id: m.getId(),
        from: from,
        subject: m.getSubject(),
        body: m.getPlainBody().slice(0, 4000),
        date: m.getDate().toISOString()
      });
    });
  });

  if (items.length) {
    const res = UrlFetchApp.fetch(ENDPOINT, {
      method: 'post',
      contentType: 'application/json',
      headers: { 'x-inbox-secret': secret },
      payload: JSON.stringify({ mode: 'email', items: items }),
      muteHttpExceptions: true
    });
    if (res.getResponseCode() !== 200) throw new Error('Supabase: ' + res.getResponseCode() + ' ' + res.getContentText());
  }
  threads.forEach(function (t) { t.addLabel(label); });
}
