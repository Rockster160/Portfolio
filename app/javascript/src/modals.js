$(document).ready(function() {
  showModal = function(modal_str) {
    var modal = $(modal_str)
    var content = $(modal).find(".modal-content")

    // A close still animating would otherwise finish afterward and hide it again.
    modal.stop(true)
    content.stop(true)
    $(modal).css("opacity", 0).removeClass("hidden").addClass("shown")
    modal.animate({ opacity: 1 }, 300)

    content.css({ top: -300 })
    content.animate({ top: 0 }, 300)
    modal.trigger("modal.shown")
  }
  hideModal = function(modal_str) {
    if (!modal_str) { hideModal(".modal.shown") }
    var modal = $(modal_str)
    var content = $(modal).find(".modal-content")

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
