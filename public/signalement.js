// Bouton « Signaler un problème » : capture du rendu et de l'orthophoto sur l'emprise affichée,
// envoyées avec une description à /api/signalement (src/worker.js).
const COTE_MAX = 1600; // pixels, plus grand côté des images envoyées

const jpeg = toile => new Promise((ok, echec) =>
  toile.toBlob(b => b ? ok(b) : echec(new Error('capture impossible')), 'image/jpeg', 0.85));

function taille(largeur, hauteur) {
  const k = Math.min(1, COTE_MAX / Math.max(largeur, hauteur));
  return [Math.round(largeur * k), Math.round(hauteur * k)];
}

// Vue affichée sans l'orthophoto. La toile WebGL n'est lisible que pendant l'événement « render ».
async function capturerRendu(map) {
  const visibilite = map.getLayoutProperty('ortho', 'visibility') ?? 'visible';
  map.setLayoutProperty('ortho', 'visibility', 'none');
  try {
    await new Promise(ok => { map.once('idle', ok); map.triggerRepaint(); });
    const copie = await new Promise(ok => {
      map.once('render', () => {
        const source = map.getCanvas();
        const toile = document.createElement('canvas');
        [toile.width, toile.height] = taille(source.width, source.height);
        toile.getContext('2d').drawImage(source, 0, 0, toile.width, toile.height);
        ok(toile);
      });
      map.triggerRepaint();
    });
    return await jpeg(copie);
  } finally {
    map.setLayoutProperty('ortho', 'visibility', visibilite);
  }
}

async function capturerOrtho(map, wms, bornes) {
  const so = maplibregl.MercatorCoordinate.fromLngLat(bornes.getSouthWest());
  const ne = maplibregl.MercatorCoordinate.fromLngLat(bornes.getNorthEast());
  const DEMI = 20037508.342789244; // Web Mercator (EPSG:3857), en mètres
  const bbox = [(2 * so.x - 1) * DEMI, (1 - 2 * so.y) * DEMI, (2 * ne.x - 1) * DEMI, (1 - 2 * ne.y) * DEMI];
  const toile = map.getCanvas();
  const [largeur, hauteur] = taille(toile.width, toile.height);
  const url = wms.replace('{bbox-epsg-3857}', bbox.join(','))
    .replace('width=512', 'width=' + largeur).replace('height=512', 'height=' + hauteur)
    .replace('image/vnd.jpeg-png', 'image/jpeg').replace('transparent=true', 'transparent=false');
  const reponse = await fetch(url, {signal: AbortSignal.timeout(20000)});
  // En cas d'erreur, le serveur WMS répond en XML avec un statut 200.
  if (!reponse.ok || !reponse.headers.get('Content-Type')?.startsWith('image/jpeg')) throw new Error('orthophoto indisponible');
  return reponse.blob();
}

let maplibregl;

export function ajouterSignalement(bibliotheque, map, wms) {
  maplibregl = bibliotheque;
  const bouton = document.createElement('button');
  bouton.type = 'button';
  bouton.id = 'bouton-signaler';
  bouton.textContent = 'Signaler un problème';
  const boite = document.createElement('dialog');
  boite.id = 'signalement';
  boite.innerHTML = `<form>
<h1>Signaler un problème de rendu</h1>
<p>La zone affichée à l’écran est jointe au signalement.</p>
<div class="captures"><figure><img alt="Capture du rendu"><figcaption>Rendu</figcaption></figure>
<figure><img alt="Orthophoto de la zone"><figcaption>Orthophoto</figcaption></figure></div>
<label for="description">Qu’est-ce qui ne va pas ?</label>
<textarea id="description" name="description" rows="4" maxlength="2000" required></textarea>
<p class="public">Le texte, les images et les coordonnées seront publiés dans un ticket GitHub public : n’y mettez aucune information personnelle.</p>
<p class="etat" role="status"></p>
<div class="actions"><button type="button" class="fermer">Fermer</button><button type="submit">Envoyer</button></div>
</form>`;
  document.body.append(bouton, boite);

  const formulaire = boite.querySelector('form');
  const etat = boite.querySelector('.etat');
  const envoyer = boite.querySelector('[type=submit]');
  const vignettes = boite.querySelectorAll('img');
  let donnees = null;

  boite.querySelector('.fermer').addEventListener('click', () => boite.close());

  bouton.addEventListener('click', async () => {
    bouton.disabled = true;
    try {
      const bornes = map.getBounds();
      const zoom = map.getZoom();
      const [rendu, ortho] = await Promise.all([
        capturerRendu(map),
        capturerOrtho(map, wms, bornes).catch(() => null)
      ]);
      donnees = {rendu, ortho, zoom: zoom.toFixed(2),
        bbox: [bornes.getWest(), bornes.getSouth(), bornes.getEast(), bornes.getNorth()].map(v => v.toFixed(7)).join(',')};
      [rendu, ortho].forEach((image, i) => {
        URL.revokeObjectURL(vignettes[i].src);
        if (image) vignettes[i].src = URL.createObjectURL(image); else vignettes[i].removeAttribute('src');
        vignettes[i].parentElement.hidden = !image;
      });
      etat.textContent = ortho ? '' : 'Orthophoto indisponible : le signalement partira sans elle.';
      envoyer.hidden = false;
      boite.showModal();
    } finally {
      bouton.disabled = false;
    }
  });

  formulaire.addEventListener('submit', async evenement => {
    evenement.preventDefault();
    const corps = new FormData(formulaire);
    corps.set('bbox', donnees.bbox);
    corps.set('zoom', donnees.zoom);
    corps.set('rendu', donnees.rendu, 'rendu.jpg');
    if (donnees.ortho) corps.set('ortho', donnees.ortho, 'ortho.jpg');
    envoyer.disabled = true;
    etat.textContent = 'Envoi…';
    try {
      const reponse = await fetch('/api/signalement', {method: 'POST', body: corps});
      const resultat = await reponse.json().catch(() => ({}));
      if (!reponse.ok) throw new Error(resultat.erreur ?? 'envoi impossible');
      formulaire.reset();
      envoyer.hidden = true;
      const lien = Object.assign(document.createElement('a'), {href: resultat.url, target: '_blank', rel: 'noopener', textContent: 'Voir le ticket'});
      etat.replaceChildren('Merci, le signalement est enregistré. ', lien);
    } catch (e) {
      etat.textContent = 'Échec : ' + e.message + '.';
    } finally {
      envoyer.disabled = false;
    }
  });
}
