// Composer image attachments for Familiar: the shared engine (../../image_attach)
// wired to the composer's own button, its textarea for pastes, and the whole
// thread plus composer as the drop target.

import {
  createImageAttach,
  wireDrop,
  wirePaste,
  wirePicker,
} from "../../image_attach";

export function initComposerAttachments({
  composer,
  input,
  thread,
  tray,
  fileInput,
  attachBtn,
  onNotice,
}) {
  // Only a companion can print one, so the other kinds of thread take images alone.
  const takesModels = () => composer.dataset.mode === "familiar";
  const attach = createImageAttach({ tray, onNotice, takesModels });

  wirePicker(attachBtn, fileInput, attach.addFiles);
  wirePaste(input, attach.addFiles);
  wireDrop({
    zones: [composer, thread],
    target: composer,
    onImages: attach.addFiles,
    models: true,
  });

  return {
    hasReady: attach.hasReady,
    isUploading: attach.isUploading,
    settled: attach.settled,
    commit: attach.commit,
  };
}
