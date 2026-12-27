// Signalements d'erreurs de rendu (formulaire de public/signalement.js).
// Les deux captures vont dans R2, puis une issue GitHub les reprend avec le texte et l'emprise.
// Le reste du site est servi directement depuis public/.
const DEPOT = 'simonpct/osm-simonpct-fr';
const IMAGES_URL = 'https://tuiles.osm.simonpct.fr'; // domaine public du bucket
const TAILLE_MAX = 3 * 1024 * 1024; // par image
const TEXTE_MAX = 2000;

const erreur = (message, status = 400) => Response.json({erreur: message}, {status});

async function jpeg(fichier) {
  if (!(fichier instanceof File) || fichier.size > TAILLE_MAX) return null;
  const octets = new Uint8Array(await fichier.arrayBuffer());
  return octets[0] === 0xff && octets[1] === 0xd8 && octets[2] === 0xff ? octets : null;
}

// [ouest, sud, est, nord] en degrés.
function emprise(texte) {
  const v = String(texte ?? '').split(',').map(Number);
  const [o, s, e, n] = v;
  return v.length === 4 && v.every(Number.isFinite) && o >= -180 && e <= 180 && s >= -90 && n <= 90 && o < e && s < n ? v : null;
}

// Texte libre dans un bloc de code : ni mention @, ni HTML, ni Markdown interprétés.
function bloc(texte) {
  const plusLongue = Math.max(2, ...(texte.match(/`+/g) ?? []).map(s => s.length));
  const cloture = '`'.repeat(plusLongue + 1);
  return `${cloture}text\n${texte}\n${cloture}`;
}

async function signaler(requete, env) {
  const url = new URL(requete.url);
  if (requete.headers.get('Origin') !== url.origin) return erreur('origine refusée', 403);
  const ip = requete.headers.get('CF-Connecting-IP') ?? '';
  if (!(await env.LIMITE.limit({key: ip})).success) return erreur('trop de signalements, réessayez dans une minute', 429);
  if (Number(requete.headers.get('Content-Length')) > 2 * TAILLE_MAX + 100_000) return erreur('envoi trop lourd', 413);

  const form = await requete.formData().catch(() => null);
  if (!form) return erreur('formulaire illisible');
  const description = String(form.get('description') ?? '').trim();
  if (!description || description.length > TEXTE_MAX) return erreur('description vide ou trop longue');
  const bbox = emprise(form.get('bbox'));
  const zoom = Number(form.get('zoom'));
  if (!bbox || !Number.isFinite(zoom)) return erreur('emprise invalide');
  const rendu = await jpeg(form.get('rendu'));
  const ortho = await jpeg(form.get('ortho')); // absente si le WMS n'a pas répondu
  if (!rendu) return erreur('capture du rendu invalide');

  const id = `${new Date().toISOString().slice(0, 10)}-${crypto.randomUUID()}`;
  const images = Object.entries({rendu, ortho}).filter(([, octets]) => octets);
  await Promise.all(images.map(([nom, octets]) =>
    env.SIGNALEMENTS.put(`signalements/${id}/${nom}.jpg`, octets, {httpMetadata: {contentType: 'image/jpeg'}})));

  const [o, s, e, n] = bbox;
  const lat = (s + n) / 2, lon = (o + e) / 2, z = Math.round(zoom + 1); // zoom OSM = zoom MapLibre + 1
  const lien = (nom, titre) => images.some(([i]) => i === nom)
    ? `### ${titre}\n![${titre}](${IMAGES_URL}/signalements/${id}/${nom}.jpg)` : `### ${titre}\nIndisponible.`;
  const corps = [
    bloc(description),
    `**Emprise** (ouest, sud, est, nord) : \`${bbox.join(',')}\``,
    `[OpenStreetMap](https://www.openstreetmap.org/#map=${z}/${lat.toFixed(6)}/${lon.toFixed(6)}) · ` +
      `[JOSM](http://127.0.0.1:8111/load_and_zoom?left=${o}&bottom=${s}&right=${e}&top=${n})`,
    lien('rendu', 'Rendu'),
    lien('ortho', 'Orthophoto')
  ].join('\n\n');

  const reponse = await fetch(`https://api.github.com/repos/${DEPOT}/issues`, {
    method: 'POST',
    headers: {Authorization: `Bearer ${env.GITHUB_TOKEN}`, Accept: 'application/vnd.github+json', 'User-Agent': 'signalement-rendu'},
    body: JSON.stringify({title: `Signalement de rendu : ${lat.toFixed(5)}, ${lon.toFixed(5)}`, body: corps, labels: ['signalement']})
  });
  if (!reponse.ok) {
    console.error('GitHub', reponse.status, await reponse.text());
    await env.SIGNALEMENTS.delete(images.map(([nom]) => `signalements/${id}/${nom}.jpg`));
    return erreur('enregistrement impossible, réessayez plus tard', 502);
  }
  return Response.json({url: (await reponse.json()).html_url}, {status: 201});
}

export default {
  async fetch(requete, env) {
    if (new URL(requete.url).pathname !== '/api/signalement') return new Response('Introuvable', {status: 404});
    if (requete.method !== 'POST') return erreur('méthode refusée', 405);
    return signaler(requete, env);
  }
};
