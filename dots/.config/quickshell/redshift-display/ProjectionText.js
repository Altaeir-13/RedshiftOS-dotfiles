.pragma library

const pt = {
    "PC screen only": "Tela do computador somente",
    "Duplicate": "Duplicar",
    "Extend": "Estender",
    "Second screen only": "Segunda tela somente",
    "Active": "Ativo",
    "Unavailable": "Indisponível",
    "No external displays available.": "Nenhum monitor externo disponível.",
    "Different aspect ratios can cause bars or stretching.": "Proporções diferentes podem causar faixas ou distorção.",
    "Keep these display settings?": "Manter estas configurações de tela?",
    "Reverting in %1 s": "Reversão em %1 s",
    "Keep changes": "Manter alterações",
    "Revert": "Reverter",
    "Adjusting displays…": "Ajustando os monitores…",
    "Could not apply this projection.": "Não foi possível aplicar esta projeção.",
    "Reading display settings…": "Consultando a configuração de tela…",
    "Could not read display settings.": "Não foi possível consultar a configuração de tela.",
    "Close": "Fechar"
};

function resolve(controller, key) {
    const translated = controller.translate(key);
    if (translated !== key)
        return translated;
    return controller.language.startsWith("pt") ? (pt[key] ?? key) : key;
}
