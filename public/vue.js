// Choix du fond, en bas à droite : la carte, la comparaison à séparateur vertical, ou l'orthophoto seule.
// Le bouton carré montre l'orthophoto du lieu affiché, en direct.
const VUES = [['carte', 'Carte'], ['comparer', 'Comparer'], ['ortho', 'Ortho']];

export function ajouterVue(maplibregl, map, sourceOrtho) {
  const conteneur = map.getContainer();
  const element = (balise, id, parent) => {
    const e = document.createElement(balise);
    if (id) e.id = id;
    parent?.append(e);
    return e;
  };
  // Carte secondaire, sans interaction, qui suit la principale.
  function suiveuse(cible, recul) {
    const autre = new maplibregl.Map({container: cible, interactive: false, attributionControl: false,
      center: map.getCenter(), zoom: map.getZoom() - recul,
      style: {version: 8, sources: {ortho: sourceOrtho}, layers: [{id: 'ortho', type: 'raster', source: 'ortho'}]}});
    map.on('move', () => autre.jumpTo({center: map.getCenter(), zoom: map.getZoom() - recul}));
    return autre;
  }

  const boite = element('div', 'vue', document.body);
  const choix = element('div', 'vue-choix', boite);
  choix.setAttribute('role', 'group');
  choix.setAttribute('aria-label', 'Fond de carte');
  const bouton = element('button', 'vue-bouton', boite);
  bouton.type = 'button';
  const apercu = element('div', 'vue-apercu', bouton);
  suiveuse(apercu, 1);

  // L'orthophoto de la comparaison est posée sur la carte, sous les fiches, et découpée au séparateur.
  const calque = element('div', 'vue-comparaison');
  map.getCanvasContainer().after(calque);
  calque.style.position = 'absolute'; // sinon .maplibregl-map impose « relative »
  const separateur = element('input', 'vue-separateur', document.body);
  Object.assign(separateur, {type: 'range', min: 0, max: 1000, value: 500, autocomplete: 'off'});
  separateur.setAttribute('aria-label', 'Séparateur entre la carte et l’orthophoto');
  const trait = element('div', 'vue-trait', document.body);
  let comparaison = null, vue = 'carte';

  function couper() {
    const part = separateur.value / 1000;
    const x = `calc(22px + (100% - 44px) * ${part})`; // centre de la poignée (44 px de large)
    calque.style.clipPath = `inset(0 0 0 ${x})`;
    trait.style.left = x;
    if (vue === 'comparer') conteneur.dataset.coupe = 22 + (conteneur.clientWidth - 44) * part;
    else delete conteneur.dataset.coupe;
  }

  function choisir(nouvelle) {
    vue = nouvelle;
    calque.hidden = separateur.hidden = trait.hidden = vue !== 'comparer';
    if (vue === 'comparer') {
      if (comparaison) {
        comparaison.resize();
        comparaison.jumpTo({center: map.getCenter(), zoom: map.getZoom()});
      } else {
        comparaison = suiveuse(calque, 0);
      }
    }
    map.setLayoutProperty('ortho', 'visibility', vue === 'ortho' ? 'visible' : 'none');
    for (const b of choix.children) b.setAttribute('aria-pressed', b.value === vue);
    const suivante = VUES[(VUES.findIndex(([v]) => v === vue) + 1) % VUES.length][1];
    bouton.title = `Orthophoto 2026 : passer à la vue « ${suivante} »`;
    bouton.setAttribute('aria-label', bouton.title);
    couper();
  }

  for (const [valeur, libelle] of VUES) {
    const b = element('button', null, choix);
    Object.assign(b, {type: 'button', value: valeur, textContent: libelle});
    b.addEventListener('click', () => choisir(valeur));
  }
  bouton.addEventListener('click', () =>
    choisir(VUES[(VUES.findIndex(([v]) => v === vue) + 1) % VUES.length][0]));
  separateur.addEventListener('input', couper);
  map.on('resize', couper);
  choisir('carte');
}
