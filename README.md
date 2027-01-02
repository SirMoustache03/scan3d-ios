# Scan3D v0.4.5 — protótipo iOS LiDAR

Primeira versão de uma app para iPhone Pro com LiDAR que mostra a malha 3D a formar-se em tempo real sobre o objeto e exporta um STL em milímetros para abrir no Bambu Studio.

## O que esta versão faz

- Usa ARKit Scene Reconstruction com LiDAR e desenha a malha em tempo real sobre a câmara.
- **Scan guiado:** barra de cobertura com 8 posições à volta da peça + vista de cima, percentagem, indicações do que falta, distância ao centro e qualidade do tracking.
- **Malha sem a mesa:** a malha visível e a exportação ignoram as superfícies que o ARKit classifica como mesa, chão, parede, teto, janela e porta, para a leitura se concentrar na peça.
- **Menus que se escondem:** botão “Esconder menus e ver a peça” deixa só uma barra fina com cobertura e indicação; a malha visível fica limitada à zona do raio à volta do centro, sem paredes/chão a tapar a peça.
- Marcar/apagar centro, anel laranja com o raio de exportação, pausar/continuar e mostrar/esconder a malha.
- Botão **Foto** para guardar fotografias de referência durante o scan.
- **Remover mesa** ao exportar: retira os triângulos horizontais ao nível mais baixo (a mesa).
- Exporta **STL binário ou OBJ**, em milímetros, Z para cima, centrado no centro marcado e com a base em Z = 0.
- Mostra as **medidas da caixa envolvente** e uma **pré-visualização** da malha (cima/frente/lado).
- **Modo detalhado com cor (Object Capture da Apple):** captura guiada com fotografias + LiDAR, opção de virar a peça, reconstrução no próprio iPhone para **USDZ com textura**, medidas da caixa envolvente e **conversão gratuita para STL/OBJ**.
- **Medir entre dois pontos** na malha LiDAR, com marcadores e distância em mm.
- **Pré-visualização 3D rotativa** (arrastar para rodar, pinça para zoom), além das vistas cima/frente/lado.
- **Área grande:** raio de exportação até 2 m, com atalhos Peça (20 cm) e Área grande (1,5 m).
- **Correção por paquímetro:** escolhe comprimento, largura ou altura, introduz a medida real em mm e a app escala uniformemente todo o modelo (com proteção contra correções absurdas fora de 50–200%).
- **Biblioteca** com os ficheiros exportados, para partilhar ou apagar.
- Ecrã de ajuda com o passo a passo dentro da app.
- **Duas passagens para o modelo completo:** passagem 1 (cima e lados), virar a peça, passagem 2 (parte de baixo); a app alinha as duas malhas pelos centros marcados, desfaz a viragem (para a frente ou para o lado), junta-as, fecha buracos pequenos e permite ajustar rotação/altura do alinhamento antes de exportar como `Scan3D-completo-….stl`.

## Limitações da v0.4.5

- A malha LiDAR é mais grosseira do que fotogrametria/Object Capture e não tem textura.
- A remoção da mesa é automática mas simples: pode deixar restos ou cortar bases muito planas; confirma na pré-visualização.
- O alinhamento das duas passagens depende de marcares o centro no mesmo ponto da peça e de indicares bem como a viraste; usa os ajustes de rotação/altura e a pré-visualização para corrigir.
- O fecho de buracos é simples (leque até ao centro do buraco): fecha falhas pequenas, mas não reconstrói geometria em falta nem garante um sólido perfeito para impressão.
- Peças pretas, brilhantes, transparentes ou com detalhes muito finos podem sair incompletas.

## Compilar sem Mac (GitHub Actions)

1. Cria uma conta GitHub, se ainda não tiveres.
2. Cria um repositório novo. Público torna os minutos macOS do GitHub Actions gratuitos; privado também funciona, mas consome a quota da conta.
3. Faz upload do **conteúdo** desta pasta para a raiz do repositório, incluindo a pasta escondida `.github`.
   - No Windows, ativa **Ver > Mostrar > Itens ocultos** no Explorador de Ficheiros para veres `.github`.
   - Não coloques uma pasta extra por cima: `project.yml`, `Scan3D` e `.github` devem ficar na raiz do repositório.
4. No GitHub, abre **Actions** e ativa os workflows, se for pedido.
5. Abre **Build iOS (unsigned IPA)** e carrega em **Run workflow**.
6. Quando terminar com sucesso, abre a execução e descarrega o artefacto **Scan3D-unsigned-ipa**.
7. Descompacta o artefacto: dentro está `Scan3D-unsigned.ipa`.

Se a compilação falhar, copia o erro vermelho do passo que falhou ou faz captura de ecrã e envia ao Astro para corrigir o código.

## Instalar no iPhone com SideStore (via gratuita)

Segue sempre a documentação atual do SideStore, porque a Apple altera por vezes o processo de início de sessão:
https://github.com/sidestore/sidestore-docs/blob/HEAD/docs/installation/prerequisites.mdx

Resumo:

1. No PC Windows, instala o iTunes e o **iloader** apenas a partir das ligações oficiais da documentação do SideStore.
2. Liga o iPhone 14 Pro por cabo USB, desbloqueia-o e toca em **Confiar**.
3. No iloader, inicia sessão com uma conta Apple e instala **SideStore (Stable)**.
   - Nunca envies a tua palavra-passe Apple ao Astro nem a coloques no GitHub.
   - Para reduzir risco, podes usar uma conta Apple secundária gratuita só para sideloading, sem a iniciares nas Definições do iPhone.
4. No iPhone, confia no perfil em **Definições > Geral > VPN e Gestão de Dispositivos**.
5. Ativa **Definições > Privacidade e Segurança > Modo de Programador**, se o iOS o pedir, e reinicia quando solicitado.
6. Configura a VPN local indicada na documentação atual do SideStore e liga-te a Wi-Fi.
7. Abre o SideStore, inicia sessão com a mesma conta usada no iloader e atualiza o próprio SideStore uma vez.
8. Passa `Scan3D-unsigned.ipa` para a app **Ficheiros** do iPhone (por exemplo, iCloud Drive ou descarregando o artefacto no Safari).
9. No SideStore, vai a **My Apps > +** e escolhe o IPA.

Com conta Apple gratuita, as apps instaladas assim expiram ao fim de 7 dias se não forem atualizadas e há limite de 3 apps sideloaded ao mesmo tempo, incluindo o SideStore. Atualiza-as no SideStore ligado a Wi-Fi antes de expirarem.

Se o início de sessão dentro do SideStore falhar por alterações recentes da Apple, usa a opção **Import IPA** do iloader no PC para instalar diretamente o Scan3D enquanto o SideStore não é corrigido.

## Como digitalizar uma peça

1. Coloca a peça sobre uma superfície mate, com boa luz e sem a moveres durante o scan.
2. Abre o Scan3D e aponta a mira central para o meio da peça.
3. Toca em **Marcar centro**.
4. Ajusta o raio para cobrir a peça sem apanhar demasiada mesa: começa com 20 cm.
5. Move o telemóvel devagar à volta da peça, a cerca de 25–50 cm, seguindo a barra de cobertura até às 8 posições e à vista de cima.
6. Toca em **Terminar passagem 1**. Vira a peça ao contrário — para a frente ou para o lado, como escolheres na app — sem a rodares na mesa, e toca em **começar passagem 2**.
7. Marca o centro da parte de baixo (o mesmo ponto da peça), digitaliza outra vez e toca em **Juntar passagens**.
8. No separador **Exportar**, confirma o alinhamento na pré-visualização, ajusta rotação/altura e rejunta se for preciso. Mede uma dimensão real com o paquímetro, aplica a **correção de escala** e depois **Exportar STL**.
9. Toca em **Partilhar** e guarda/envia o ficheiro para o PC.
8. Abre o STL no Bambu Studio. A escala já vai em milímetros; confirma uma medida conhecida antes de imprimir.

## Próximos passos planeados

1. Confirmar que compila e instala no iPhone 14 Pro.
2. Testar com uma peça simples e medir o erro no Bambu Studio/paquímetro.
3. Afinar a remoção da mesa e o recorte com base no primeiro teste real.
4. Afinar o alinhamento das duas passagens com o primeiro teste real (idealmente com alinhamento automático tipo ICP).
5. Acrescentar modo detalhado com Object Capture/fotogrametria e reparação da malha.
