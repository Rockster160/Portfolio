flashRemoverTimer = null;

function resetFlashTimer(delay) {
  clearTimeout(flashRemoverTimer);
  flashRemoverTimer = setTimeout(function() {
    dismissFlash()
  }, delay || 8000)
}

dismissFlash = function() {
  $('body .flash-banner').animate({'right': '-350px'}, 500, function() {
    $(this).remove()
  })
}
$(document).on('click touchstart', '.dismiss-flash', function() {
  dismissFlash()
})
// A page settling into place as it opens scrolls too, which took the message away before it could
// be read.
const READ_MS = 3000;
let shownAt = Date.now();
$(window).scroll(function() { if (Date.now() - shownAt > READ_MS) dismissFlash() })

// The same markup the server draws (layouts/_flash), made here so it shows with no connection too.
addFlash = function(message, type, delay) {
  $('body .flash-banner').remove();
  const banner = $('<div class="flash-banner"><div class="flash-container"><div class="dismiss-flash"><a><i class="fa fa-times-circle-o"></i></a></div></div></div>');
  banner.addClass('flash-' + type).css({'right': '-350px'});
  banner.find('.flash-container').prepend(document.createTextNode(message));
  $('body').append(banner);
  banner.animate({'right': '20px'}, 400);
  shownAt = Date.now();
  resetFlashTimer(delay);
}

addFlashNotice = function(message, delay) {
  addFlash(message, 'notice', delay);
}

addFlashAlert = function(message, delay) {
  addFlash(message, 'alert', delay);
}

$(document).ready(function() {
  resetFlashTimer();
})
