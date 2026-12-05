# Programas e certificados sem abrir a tela

Em **Meus dispositivos**, o botão **Programas e certificados** (só em computadores Windows) lista, instala e
remove programas e certificados por uma conexão de arquivos, sem abrir a tela da máquina.

## Requisitos
- Máquina ligada, Windows, com o H3 Suporte **instalado** (o serviço roda como SYSTEM). Portátil é recusado.
- As duas pontas na versão que traz o recurso.
- Permissões de teclado/mouse e de arquivos liberadas na máquina. Quem as tem instala programas como SYSTEM,
  inclusive numa conexão de arquivos aceita por clique.
- Senha guardada em Meus dispositivos (dispositivo com 2FA ou só com aprovação por clique não conecta por aqui).

## Como funciona
- Ações `g-*` na mensagem `H3Action` (`src/h3_gerenciar.rs`); o arquivo vai em blocos de 512 KB (até 1 GB)
  para `h3-temp` ao lado do executável, onde só administradores escrevem, e é apagado depois do uso.
- Programas: `.msi` com `/qn /norestart`; `.exe` exige parâmetros silenciosos. Desinstalação usa o MSI ou o
  `QuietUninstallString`; sem eles, pede parâmetros. Prazo de 20 minutos por ação.
- Certificados: lojas do computador `My`, `Root`, `CA` e `TrustedPublisher`.
- Instalações e remoções vão para a auditoria de arquivos (campo `h3_gerenciar`), sem a senha do certificado.

## Limites
- Programas instalados só para um usuário (HKCU) não aparecem.
- Se a conexão cair, a ação já iniciada continua, mas o resultado não chega: atualize a lista.
- Um certificado raiz permite interceptar o tráfego da máquina: instale só os de origem conhecida.
