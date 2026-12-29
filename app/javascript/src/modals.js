$(document).ready(function() {
  // What had focus when each modal opened, given it back when that modal closes.
  var openers = new WeakMap()
  var typable = "input:not([type=hidden], [type=checkbox], [type=radio], [type=color], [type=button], [type=submit]), textarea"
  var onTouch = function() { return window.matchMedia("(pointer: coarse)").matches }
  var isVisible = function(el) { return el.isConnected && el.getClientRects().length > 0 }

  // Whatever opened the modal may be in another one that has closed since: that one's own opener then.
  function openerFor(modal) {
    var opener = openers.get(modal)
    var within = opener && opener.closest(".modal")
    if (within && !within.classList.contains("shown")) { return openers.get(within) }
    return opener
  }

  // Runs after what opened the modal has had its turn, so a field it picks keeps the focus. Only a
  // form's first field is taken up: one on a page of details is an extra. A touch screen gets the
  // close button rather than a field, which would bring its keyboard up.
  function focusInto(modal) {
    if (!modal.classList.contains("shown") || modal.contains(document.activeElement)) { return }
    var field = onTouch() ? null : Array.from(modal.querySelectorAll(typable)).find(function(el) {
      return el.form && !el.disabled && !el.readOnly && isVisible(el)
    })
    var target = field || modal.querySelector(".close-btn") || modal
    target.focus({ preventScroll: true })
  }

  function focusBack(modal) {
    var focused = document.activeElement
    var opener = openerFor(modal)
    if (focused && focused !== document.body && !modal.contains(focused)) { return }
    if (focused && focused !== document.body) { focused.blur() }
    if (!opener || !isVisible(opener) || (onTouch() && opener.matches(typable))) { return }
    opener.focus({ preventScroll: true })
  }

  showModal = function(modal_str) {
    var modal = $(modal_str)
    var content = $(modal).find(".modal-content")
    modal.each(function() {
      var focused = document.activeElement
      if (this.classList.contains("shown") || this.contains(focused)) { return }
      openers.set(this, focused === document.body ? null : focused)
    })

    // A close still animating would otherwise finish afterward and hide it again.
    modal.stop(true)
    content.stop(true)
    $(modal).css("opacity", 0).removeClass("hidden").addClass("shown")
    modal.animate({ opacity: 1 }, 300)

    content.css({ top: -300 })
    content.animate({ top: 0 }, 300)
    modal.trigger("modal.shown")
    modal.each(function() { setTimeout(focusInto, 0, this) })
  }
  hideModal = function(modal_str) {
    if (!modal_str) { hideModal(".modal.shown") }
    var modal = $(modal_str)
    var content = $(modal).find(".modal-content")
    var closing = modal.filter(".shown").get()

    $(modal).css("opacity", 1).removeClass("hidden").addClass("shown")
    modal.animate({ opacity: 0 }, {
      duration: 300,
      complete: function() {
        $(modal).css("opacity", 0).addClass("hidden").removeClass("shown")
      }
    })

    content.css({ top: 0 })
    content.animate({ top: -300 }, 300)
    modal.trigger("modal.hidden")
    closing.forEach(focusBack)
  }
  $("[data-modal]").click(function(evt) {
    evt.preventDefault()
    showModal($(this).attr("data-modal"))
    return false
  })
  $("[data-dismiss]").click(function(evt) {
    evt.preventDefault()
    hideModal($(this).attr("data-dismiss"))
    return false
  })

  // A press that began in the modal isn't one outside it, wherever it was let go: what was under
  // it can move mid-press, and closing would throw away what's been filled in.
  var pressedInside = false
  document.addEventListener("mousedown", function(evt) {
    pressedInside = $(evt.target).parents(".modal").length > 0
  }, true)

  $(document).click(function(evt) {
    var fromInside = pressedInside
    pressedInside = false
    if (fromInside) { return }
    if ($(".modal.shown").length > 0) {
      if ($(evt.target).parents(".modal").length == 0) {
        hideModal(".modal.shown")
      }
    }
  })
  $("[data-onload-modal]").each(function() {
    showModal($(this).attr("data-onload-modal"))
    this.remove()
  })
})
