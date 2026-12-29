// Place your application-specific JavaScript functions and classes here
// This file is automatically included by javascript_include_tag :defaults

// Eigenes jQuery verwenden, da Version aus jquery_rails $.browser nicht unterstützte
// jquery_3.1.0 statt 2.1.4 führt zu Problemen beim Ändern der Spaltenbreite
//= require jquery-3.7.0.min
//= require jquery-ui.min
//= require jquery.ui.touch-punch.js
// jquery_ujs.js aus gem jquery-rails nach vendor/assets/javascript kopiert, da im gem selbst nicht gefunden, statt dessen: sprocket-Error
//= require jquery_ujs
//= require jquery-ui-timepicker-addon
//= require jquery_table2CSV
//= require flot/jquery.flot
//= require flot/jquery.flot.time
//= require flot/jquery.flot.resize
//= require flot/jquery.flot.crosshair
//= require flot/jquery.flot.selection
//= require flot/jquery.flot.stack
//= require jquery.event.drag-2.3.0
//= require slick.core
//= require slick.grid
//= require slick.dataview
//= require superfish/hoverIntent
//= require superfish/superfish
//= require jstree
//= require jquery.easytabs
//= require codemirror/codemirror.js
//= require codemirror/sql.js
//= require codemirror/search.js
//= require codemirror/searchcursor.js
//= require jquery.contextMenu.js
// https://github.com/digitalbazaar/forge RSA encryption
//= require forge.min.js
//= require_tree .

"use strict";





// global gültige Variable im js, wird von EnvController.setDatabase gesetzt entsprechend der Spracheinstellung
// Top-level globals must stay `var` — server-emitted JS (e.g. env_controller#set_database) eval'd via process_ajax_success may redeclare these (`var session_locale = ...`).  `let` would throw "Can't create duplicate variable".
var session_locale = "en";
var indicator_call_stack_depth = 0;                                             // only last returning ajax call is closing indicator

function log_stack(message){
    let e = new Error();
    console.log('===================' + message + '==================');
    console.log(e.stack);
}

// Handle javascript errors
window.onerror = function (msg, url, lineNo, columnNo, error) {
    hideIndicator('');                                                          // close indicator window
    indicator_call_stack_depth = 0;                                             // ensure start with 0 at next indicator open

    alert('Error: '+msg+'\nURL: '+url+'\nLine-No.: '+lineNo+'\nColumn-No.: '+columnNo+'\n'+ (error.stack ? error.stack : "" ) );
    return false;
};

// does the browser support ES6 ?
function supportsES6() {
    try {
        new Function("(a = 0) => a");
        return true;
    }
    catch (err) {
        let message = 'Browser does not support ES6: '+err;
        console.log(message);
        alert(message);
        return false;
    }
};


// soll der Indikator angezeigt werden für aktuelle url ?
function useIndicator(url){

    function exclude_action_hit(exclude_url){
        return url.indexOf(exclude_url) !== -1;
    }

    if (url === undefined)
        return true;

    return  (!(
        exclude_action_hit('env/repeat_last_menu_action') ||
        exclude_action_hit('dba_history/getSQL_ShortText')
    ));
}

function showIndicator(url) {
    if (useIndicator(url)){                                          // Unterdrücken der Anzeige Indikator
        indicator_call_stack_depth = indicator_call_stack_depth + 1;
        jQuery("#ajax_indicator").dialog("open");
    }
}

function hideIndicator(url) {
    if (useIndicator(url)) {                                          // Unterdrücken des Löschens des Indikator
        indicator_call_stack_depth = indicator_call_stack_depth - 1;
        if (indicator_call_stack_depth < 0)
            indicator_call_stack_depth = 0;
        if (indicator_call_stack_depth === 0)                                    // last call of stacked ajax calls
            jQuery("#ajax_indicator").dialog("close");
    }
}

function closeAllTooltips(self_tooltip){
    jQuery('.tooltip_class').each(function(){                                   // Test each open tooltip to be closed
        if (!self_tooltip || jQuery(this).attr('id') !== self_tooltip.attr('id')){   // down close requestung tooltip itself
//            jQuery(this).remove();                                              // close other tooltip than requesting
            jQuery(this).fadeOut({duration: 200});                              // close other tooltip than requesting
        }
    });

}

// copy text to clipboard, must be executed from mouse action
// ensure that the parameter text is enclode in backticks to allow single and double quotes inside
function copy_to_clipboard(text){
    let copy_elem = jQuery('<textarea id="copy_to_clipboard_text_area"></textarea>').val(text); // val() instead of HTML concatenation, text may contain request content

    copy_elem.css('position', 'absolute');                                      // Ensure that current scroll position is not changed

    jQuery(document.body).append(copy_elem);
    //copy_elem.focus();                                                        // not really necessary to work in Firefox. Needed by other browsers?
    copy_elem.select();

    let successful = true;
    try {
        successful = document.execCommand('copy');
    }
    catch (err) {
        successful = false;
    }
    copy_elem.remove();
    if (!successful){
        alert('Error copying following text to clipboard:\n'+text);
    }
}

// jQuery.UI Tooltip verwenden
function register_tooltip(jquery_object){
    jquery_object.tooltip({                                              // ui-tooltips verwenden
        classes: {'ui-tooltip': 'tooltip_class'},
        open: function(event, ui){
            closeAllTooltips(ui.tooltip);
        },
        show: {
            effect: "slideDown",
            duration: 200,
            delay: 1000
        },
        hide: {
            effect: "slideUp",
            duration: 200
        }
    });
}



// DOM-Tree auf doppelte ID's testen
async function check_dom_for_duplicate_ids() {
    let idDictionary = {};
    jQuery('[id]').each(function() {
        idDictionary[this.id] === undefined ? idDictionary[this.id] = 1 : idDictionary[this.id] ++;
    });
    for (const [id, count] of Object.entries(idDictionary)) {
        if (count > 1) {
            const test_elem = jQuery('#'+id);
            console.warn("Duplicate html-IDs in Dom-Tree:\nID " + id + " was used " + count + " times: "+test_elem.html());
            console.log("====================================================================================");
            test_elem.each(function(index, element) {
                console.log(jQuery(element).html());
                console.log(jQuery(element).parent().attr("id") + " "+jQuery(element).parent().attr("class"));
            });
            console.log("====================================================================================");
        }
    }
}



var SQL_shortText_Cache = {};                                                   // Cache für SQL-IDs (var: top-level global, see comment near session_locale)


// Erweitern des Hints für SQL-ID um SQL-Text
function expand_sql_id_hint(id, sql_id){
    function get_content(id, short_text){
        return $('#'+id).attr('prefix')+"\n"+short_text;
    }

    // Title setzen mit Text
    function set_sql_title(id, short_text){
        jQuery('#'+id).attr('title', get_content(id, short_text));
    }

    if (SQL_shortText_Cache[sql_id]){
        set_sql_title(id, SQL_shortText_Cache[sql_id]);
    }
    else {
        SQL_shortText_Cache[sql_id] = "< SQL-Text: request in progress>";        // Verhindern, dass während der Abfrage erneut nachgefragt wird
        jQuery.ajax({url: "dba_history/getSQL_ShortText?sql_id="+sql_id+'&browser_tab_id='+browser_tab_id,
            dataType: "json",
            success: function(response) {
                if (response['sql_short_text']){
                    SQL_shortText_Cache[sql_id] = response['sql_short_text'];   // Cachen Ergebnis
                    set_sql_title(id, response['sql_short_text']);              // Title setzen
                    // jQuery(".ui-tooltip-content").html(get_content(id, response.sql_short_text));         // bringt hintereinander alle Treffer
                }
            }
        });
    }
}

/**
 * Write detailed exception info to browser console.
 * @param exception     Caught exception object.
 * @param xhr           Complete request object.
 */
function log_exception_to_console(exception, xhr){
    console.log(' ');
    console.log('>>>>>>>>>>> Exception caught <<<<<<<<<<<');
    console.log('Message: ' + exception.message);
    console.log('Line: ' + exception.line + ' Column: '+ exception.column);
    console.log('Source URL: '+ exception.sourceURL);
    console.log(' ');
    console.log('>>> Stack trace following:');
    exception.stack.split("\n").forEach(function(item){console.log(item);});

    console.log(' ');
    console.log('>>> xhr.responseText with line numbers following:');
    xhr.responseText.split("\n").forEach(function(item, index){console.log((index +1) + ':  ' + item);});
    console.log('>>>>>>>>>> End of exception output <<<<<<<<<<<');
}

// Process ajax success event
// Parameter:
//   data:          response data string
//   xhr:           jqXHR object
//   target:        dom-id if target for html-response
function process_ajax_success(data, xhr, target, options){
    try {
        options = options || {};

        if (!options.retain_status_message) {                                        // hide status bar not suppressed
            hide_status_bar();
        }

        if (xhr.getResponseHeader("content-type").indexOf("text/html") >= 0) {
            $('#' + target).children().remove();                                // remove all children of target including their event handlers and data objects
            $('#' + target).html(data);                                         // render html in target dom-element
        } else if (xhr.getResponseHeader("content-type").indexOf("text/javascript") >= 0) {
            eval(data);                                                         // Execute as javascript
        } else {
            alert("Unsupported content type in ajax response: " + xhr.getResponseHeader("content-type"));
        }
    }
    catch(err) {
        indicator_call_stack_depth = 0;                                         // reset indicator regardless of error
        hideIndicator();
        log_exception_to_console(err, xhr);
        throw("\nException: " + err.message + "\nSee browser console for details.\n");
    }
}

// call ajax with data type html
// Parameter:
//   update_area:   div-element as target for html-response
//   controller:    Controller-name
//   action:        Action-name
//   payload:       data for transfer as JSON-object
//   options:       object with several options
//      element:                    DOM-Element on_click is called for (this in on_click) to bind slickgrid refresh
//      retain_status_message:      Don't hide status bar
function ajax_html(update_area, controller, action, payload, options){
    options = options || {};

    jQuery.ajax({
        method: "POST",
        dataType: "html",
        success: function (data, status, xhr) {
            process_ajax_success(data, xhr, update_area, options);              // Fill target div with html-response

            if (options.element){                                               // refresh only if valid element is given in call
                let obj = jQuery(options.element);
                if (obj.parents(".slick-cell").length > 0){                     // ajax wurde aus einer slickgrid-Zelle heraus aufgerufen
                    let grid_extended = obj.parents('.slickgrid_top').data('slickgridextended');
                    if (!grid_extended){
                        console.log("No slickgridextended found in data for "+obj.parents(".slick-cell").html());
                    } else {
                        grid_extended.save_new_cell_content(obj);               // unterstellen, dass dann auch der Inhalt dieser Zelle geändert sein könnte
                    }
                }
            }
        },
        url: controller+'/'+action+'?window_width='+jQuery(window).width()+'&browser_tab_id='+browser_tab_id,
        data: payload
    });
}


// bind ajax:success to store html-response in target
// used by ajax calls submitted via ruby methode "ajax_form"
// Ensure by "unbind" that only one handler is registered even if multiple called
// Parameter:
//   element:     DOM-Element as jQuery
//   target:      target DOM-ID for response
function bind_ajax_html_response(element, target){
    element.unbind("ajax:success").bind("ajax:success", function(event, data, status, xhr) {
        process_ajax_success(data, xhr, target);
    });
}

// einmaliges Binden der allgemeinen Ajax-Callbacks für Dokument
function bind_ajax_callbacks() {
    jQuery(document)
        .ajaxSend(function(event, jqXHR, ajaxOptions){
            closeAllTooltips();
            showIndicator(ajaxOptions.url);
        })
        .ajaxComplete(function(event, jqXHR, ajaxOptions){
            check_dom_for_duplicate_ids();        // nur relevant fuer Debugging-Zwecke
            hideIndicator(ajaxOptions.url);
        })
        .ajaxError(function(event, jqXHR, ajaxSettings, thrownError){
            indicator_call_stack_depth = 0;                                     // Ensure indicator is hidden in any cases
            hideIndicator(ajaxSettings.url);
            jQuery("#error_dialog_status").html('Error : '+thrownError+'<br>Status: '+jqXHR.status+' ('+jqXHR.statusText+')<br/><br/>');

            let error_dialog_content = jQuery("#error_dialog_content");

            if (typeof jqXHR.responseText === 'undefined'){                        // Server nicht erreichbar
//            if (jqXHR.responseText == undefined){                               // Server nicht erreichbar
                error_dialog_content.text('Panorama-Server is not available');
            } else {
                if (jqXHR.responseText.search('Error at Panorama server ') === -1 && jqXHR.status !== 500) {     // Error kommt nicht vom Server, sondern aus JavaScript des Browsers
                    log_stack('Error:' + thrownError);
                    error_dialog_content.text(jqXHR.responseText);              // Inhalt escapen vor Anzeige, damit nicht interpretiert wird
                } else {
                    error_dialog_content.html(jqXHR.responseText);              // Inhalt rendern, da vorformatierte Ausgabe vom Server
                }
            }

            //jQuery("#error_dialog_stacktrace").text((new Error()).stack);

            jQuery("#error_dialog").dialog("open")
                .css('width',  'auto')                                          // Evtl. manuelle Aenderungen des Dialoges bei vorherigen Aufrufen zuruecksetzen
                .css('height', 'auto')                                          // Evtl. manuelle Aenderungen des Dialoges bei vorherigen Aufrufen zuruecksetzen
            ;
        })
    ;
}

function rpad(org_string, max_length, compare_obj_id){
    let obj = jQuery('#length_control_dummy');
    let compare_obj = jQuery('#'+compare_obj_id);
    obj.css('font-size',    compare_obj.css('font-size'));      // Attribute anpassen mit Zielobjekt
    obj.css('font-family',  compare_obj.css('font-family'));    // Attribute anpassen mit Zielobjekt
    obj.html(org_string);
    while (obj.prop("scrollWidth") < max_length){
        org_string += '&nbsp;';
        obj.html(org_string);
    }
    return org_string;
}

// Sicherstellen, dass Menü in einer Zeile darstellbar ist, einklappen wenn zu eng
// aufgerufen über resize-Event
function check_menu_width() {
    let menu_ul =  jQuery('.sf-menu');
    let main_menu = jQuery('#main_menu');

    let menu_width = main_menu.width();
    if (menu_ul.data('unshrinked_menu_width') !== undefined)
        menu_width = menu_ul.data('unshrinked_menu_width');

    let tns_width  =  jQuery('#head_links').width();
    let total_width = jQuery('body').width();

    let matches = menu_width + tns_width < total_width-10;
    let menu_shrinked = jQuery('.sf-small-ul').length > 0;
    let menu_content;

    if (!matches && !menu_shrinked) {     // menu einklappen
        menu_ul.data('unshrinked_menu_width', menu_width);                      // merken der ursprünglichen Breites des Menus
        menu_content = menu_ul.html();
        // cuis-menu shows three horizontal stripes
        let newMenu = jQuery('<li><a class="sf-with-ul" id="menu_node_0" href="#"><span class="cuis-menu"></span></a><ul class="sf-small-ul"></ul></li>');
        menu_ul.html(newMenu);
        jQuery('.sf-small-ul').html(menu_content);
    }
    if (matches && menu_shrinked) { // menu ausklappen
        menu_content = jQuery('.sf-small-ul').html();
        menu_ul.html(menu_content);
        menu_ul.data('unshrinked_menu_width', main_menu.width());    // erneut die neue Breite merken (evtl. erstmals ausgeklappt)
    }
}

/**
 * beforeShow-callback for $(...).datetimepicker(), to be passed explicitly as option on every single call.
 * Reason: jquery-ui-timepicker-addon's internal beforeShow-wrapper (see _newInst in jquery-ui-timepicker-addon.js)
 * only forwards the beforeShow function given as inline option "o.beforeShow" of the concrete .datetimepicker(o) call,
 * NOT a beforeShow set via the global $.timepicker.setDefaults(...)/$.timepicker.regional. So a global default is silently ignored.
 * Adjusts time format/precision of the picker dialog to the granularity of the current field content (with or without seconds),
 * so the dialog opens positioned exactly at the timestamp currently shown in the field.
 * Note: mutating tp_inst._defaults directly (instead of returning an options object) is required here,
 * because the wrapper mentioned above does not apply the return value of beforeShow either.
 */
function adjust_datetimepicker_seconds(input, dp_inst, tp_inst){
    let has_seconds = /:\d\d:\d\d(\s|$)/.test($(input).val());
    tp_inst._defaults.timeFormat = has_seconds ? 'hh:mm:ss' : 'hh:mm';
    tp_inst._defaults.showSecond = has_seconds;
}

/**
 * Extend the title (tooltip) of elements with attribute data-extend-parent-title by the title of the nearest parent element with title.
 * Used e.g. for links inside SlickGrid cells: the cell's title (data_title) is shown in front of the link's own title.
 * Extension is done at mouseenter (before the browser shows the tooltip) because SlickGrid cells are rendered dynamically.
 * Runs before jQuery UI tooltip (delegated handlers precede the direct handler on document).
 * jQuery UI tooltip may have temporarily emptied the parent's title and stored it in data('ui-tooltip-title').
 */
jQuery(document).on('mouseenter', '[data-extend-parent-title]', function () {
    if (this.dataset.parentTitleExtended) return;                               // extend only once
    let parent_title = '';
    jQuery(this).parents('[title]').each(function () {                          // nearest parent with non-empty title
        parent_title = this.getAttribute('title') || jQuery(this).data('ui-tooltip-title') || '';
        return parent_title === '';                                             // false stops the loop
    });
    if (parent_title === '') return;                                            // retry at next mouseenter
    this.title = parent_title + (this.title ? "\n\n" + this.title : '');
    this.dataset.parentTitleExtended = '1';
});

/**
 * create a read only CodeMirror object from textarea with content
 * style of object is defined in css class .CodeMirror
 * @param id    texarea DOM-id
 */
function code_mirror_from_textarea(id, cm_options, options){
    let cm = CodeMirror.fromTextArea(document.getElementById(id),
        Object.assign(cm_options, {
            mode:  "sql",
            readOnly: true
            // viewportMargin: Infinity
        })
    );

    let cm_wrapper = $(cm.getWrapperElement());
    let max_height = 450;
    if (options.max_height)
        max_height = options.max_height;

    cm_wrapper.css('margin-top', '5px');                                        // not in stylesheet to allow others to use CodeMirror without margin
    cm_wrapper.addClass('shadow');                                              // not in stylesheet to allow others to use CodeMirror without shadow

    // Restore CodeMirror's original padding-bottom: 50px (commented out in codemirror.css, see vendor/assets/javascripts/codemirror/README).
    // Together with margin-bottom: -50px it pushes the native horizontal scrollbar of .CodeMirror-scroll (overflow: scroll) out of the
    // visible area of the wrapper. Without it Safari shows an empty native horizontal scrollbar that hides single line content.
    // Safe here because the wrapper gets an explicit height by cm.setSize, CodeMirror subtracts this gap itself (scrollGap()).
    cm_wrapper.find('.CodeMirror-scroll').css('padding-bottom', '50px');

    // Defer sizing until CodeMirror is actually laid out in the DOM.
    // Reason: when this function runs, the wrapper may still have height 0 (e.g. inside a hidden/just-injected DOM fragment).
    // jQuery UI .resizable() would then freeze that tiny height as an inline style, so CodeMirror shows less than one line.
    setTimeout(function(){
        cm.refresh();                                                           // force CodeMirror to recompute its layout after DOM insertion
        let content_height = cm.getScrollInfo().height;                         // actual required height for the content (without horizontal scrollbar)
        let target_height  = Math.min(content_height, max_height);
        cm.setSize('100%', target_height);                                      // set explicit height before .resizable() captures it

        // Reserve space for horizontal scrollbar if content is wider than the editor.
        // getScrollInfo().height does not include the scrollbar height. With overlay scrollbars (e.g. Safari on macOS) CodeMirror
        // places its own 18px high scrollbar element above the bottom of the content, which would hide a single line completely.
        let scroll_info = cm.getScrollInfo();
        if (scroll_info.width > scroll_info.clientWidth + 1) {
            let hscrollbar = cm.getWrapperElement().querySelector('.CodeMirror-hscrollbar');
            let bar_height = hscrollbar ? hscrollbar.offsetHeight : 0;
            if (bar_height > 0) {
                target_height = Math.min(content_height + bar_height, max_height);
                cm.setSize('100%', target_height);
            }
        }

        cm_wrapper.resizable();
        cm_wrapper.parent().find(".ui-resizable-se").remove();                  // Entfernen des rechten unteren resize-Cursor
        cm_wrapper.resize(function(){cm.setSize('100%', cm_wrapper.height()); });// Ensure that CodeMirror checks itself if vertical scrollbar is needed
    }, 0);
}


function show_popup_message(message){
    let div_id = 'show_popup_message_alert_box';
    let msg_div = jQuery('#'+div_id);

    // create div for dialog at body if not exists
    if (!msg_div.length){
        jQuery('body').append('<div id="'+div_id+'"></div>');
        msg_div = jQuery('#'+div_id);
    }
    msg_div
        .html(message)
        .dialog({
            title:'Panorama',
            draggable:  true,
            open:       function(/*event, ui*/){ $(this).parent().focus(); },
            width:      jQuery(window).width()*0.5,
            maxHeight:  jQuery(window).height()*0.9,
            beforeClose:function(){ msg_div.children().remove(); }     // clear div before close dialog
        })
    ;

}

var status_bar_timeout;                                                         // var: top-level global, see comment near session_locale

function hide_status_bar(){
    let status_bar = jQuery('#status_bar');

    status_bar.css('display', 'none');

    //if (status_bar.css('display') != 'none'){
    //    status_bar.slideToggle(200);                                            // hide previous status message
    //    clearTimeout(status_bar_timeout);
    //}
}

function show_status_bar_message(message, delay_ms){
    delay_ms = delay_ms || 60000;

    hide_status_bar();

    jQuery('#status_bar_content').html(message);
    jQuery('#status_bar').slideToggle(1500);
    status_bar_timeout = setTimeout(function(){ hide_status_bar(); }, delay_ms);
}

/**
 * Get a one-time nonce from the server for the next rsa_encrypt calls of one request.
 * Synchronous call, because it's needed in the onclick handler before the form is submitted.
 * @return {String} the nonce
 */
function get_browser_nonce(){
    let nonce = '';
    jQuery.ajax({type: 'POST', url: 'env/get_browser_nonce', async: false, dataType: 'text',
        success: function(data){ nonce = data; }
    });
    return nonce;
}

/**
 * Encrypt a secret using RSA asynchronous encryption
 * The nonce is encrypted together with the secret, so the encrypted value can be used only once by the server
 * @param {String} secret The value to encrypt
 * @param {String} public_key_pem The public key in PEM format
 * @param {String} nonce The one-time nonce from get_browser_nonce, the same for all secrets of one request
 * @return {String}
 */
function rsa_encrypt(secret, public_key_pem, nonce){
    // Convert the PEM-formatted public key to a Forge public key object
    const publicKey = forge.pki.publicKeyFromPem(public_key_pem);

    // Encrypt the message using 'RSAES-OAEP' which should also be the default and is corresponding with OpenSSL::PKey::RSA::PKCS1_OAEP_PADDING in Ruby
    const encrypted = publicKey.encrypt(nonce + ':' + secret, 'RSAES-OAEP');

    // Convert the encrypted message to a Base64 string
    return forge.util.encode64(encrypted);
}

function initialize_combobox_filter(select_id, filter_id){
    let opts = $('#'+select_id+' option').map(function () {
        return [[this.value, $(this).text()]];
    });
    $('#'+filter_id).keyup(function () {
        let rxp = new RegExp($('#'+filter_id).val(), 'i');
        let optlist = $('#'+select_id).empty();
        opts.each(function () {
            if (rxp.test(this[1])) {
                optlist.append($('<option/>').attr('value', this[0]).text(this[1]));
            }
        });
    });
}

/**
 * Check if a website is available / reachable
 * @param url
 * @param callback function with found state
 */
function isSiteOnline(url,callback) {
    // try to load favicon
    let timer = setTimeout(function(){
        // timeout after 5 seconds
        callback(false);
    },5000)

    let img = document.createElement("img");
    img.onload = function() {
        clearTimeout(timer);
        callback(true);
    }

    img.onerror = function() {
        clearTimeout(timer);
        callback(false);
    }

    img.src = url+"/favicon.ico";
}

/**
 * Color for wait class in graph
 * @param wait_class
 */
function wait_class_color(wait_class){
    switch(wait_class){
        case 'Administrative':
            return 'rgb(120, 131, 8)';
            break;
        case 'Application':
            return 'rgb(204, 0, 0)';
            break;
        case 'Cluster':
            return 'rgb(249, 246, 227)';
            break;
        case 'Commit':
            return 'rgb(255, 145, 77)';
            break;
        case 'Configuration':
            return 'rgb(120, 85, 8)';
            break;
        case 'Concurrency':
            return 'rgb(128, 0, 0)';
            break;
        case 'CPU':
        case 'ON CPU':
            return 'rgb(11, 244, 11)';
            break;
        case 'Other':
            return 'rgb(255, 179, 179)';
            break;
        case 'Queueing':
            return 'rgb(240, 230, 191)';
            break;
        case 'Network':
            return 'rgb(196, 181, 100)';
            break;
        case 'Scheduler':
            return 'rgb(230, 255, 236)';
            break;
        case 'System I/O':
            return 'rgb(102, 179, 255)';
            break;
        case 'User I/O':
            return 'rgb(0,0,179)';
            break;
        default:
            return null;
    }
}

/**
 * Check if an update for Panorama is available
 * @param div_id id of div where update message should be shown
 * @param current_release current release of Panorama
 */
function check4update(div_id, current_release){
    let update_div = jQuery('#'+div_id);

    // Send a GET request to the GitHub API to fetch the releases
    fetch(`https://api.github.com/repos/rammpeter/Panorama/releases`)
        .then(response => {
            const status = response.status;
             return response.json().then(data => ({ status, data }));
        })
        .then(({ status, data }) => {
            if (status >= 300) {
                throw new Error(`Status: ${status} ${JSON.stringify(data)}`);
            } else {
                // Extract the latest release tag from the response
                const latestReleaseTag = data[0].tag_name.substring(1);
                if (latestReleaseTag !== current_release)
                    update_div.html('<div style="color: red;">There is an update available: <a href="https://github.com/rammpeter/Panorama" target="_blank">'+'Version '+latestReleaseTag+'</a></div>');
                else
                    update_div.html('You are using the latest release');
            }
        })
        .catch(error => {
            console.log('Check for update failed with error: '+error);
        });

}

/**
 * Ensure that graphviz package is loaded
 * @param callback function to be called after loading the source
 */
function ensureGraphVizLoaded(callback){
    if (typeof Viz === 'undefined'){
        let script = document.createElement('script');
        script.src = 'viz-standalone.js';
        script.async = true;
        script.onload = callback;
        document.head.appendChild(script);
    } else {
        callback();
    }
}

/**
 * Reorder the rows with ports (<TR><TD PORT="...">) in the HTML-like node labels of a Graphviz graph,
 * so that each row is placed near the vertical position of the nodes it is connected with.
 * This reduces crossing edges. The positions are taken from a previous layout of the graph.
 * Each layout uses a new Viz instance, because with viz.js 3.2 the next render call of an instance
 * crashed sporadically after renderJSON ("Out of bounds call_indirect", "table index is out of bounds").
 * Fixed with viz.js 3.31, new instances are kept as protection against browsers with an older cached viz-standalone.js.
 * The caller should also use a new Viz instance for the final rendering.
 * @param dot the graph in DOT notation, each node with its whole label in one line
 * @param iterations number of layout passes
 * @returns {Promise<string>} the graph with reordered rows, the graph of the last successful pass if a layout fails
 */
async function graphviz_order_port_rows_async(dot, iterations = 2){
    for (let iteration = 0; iteration < iterations; iteration++) {
        let layout;
        try {
            layout = (await Viz.instance()).renderJSON(dot);
        } catch (error) {
            console.warn('graphviz_order_port_rows_async: layout failed, rows are not reordered further', error);
            return dot;
        }
        dot = graphviz_order_port_rows_by_layout(dot, layout);
    }
    return dot;
}

/**
 * One pass of graphviz_order_port_rows_async: reorder the rows by the positions of a layout
 * @param dot the graph in DOT notation
 * @param layout the layout of the graph as result of Viz.renderJSON
 * @returns {string} the graph with reordered rows
 */
function graphviz_order_port_rows_by_layout(dot, layout){
    const row_regex  = /<TR><TD PORT="(\w+)".*?<\/TD><\/TR>/g;
    const node_regex = /^\s*(\w+) \[label=</;
    {
        const nodes_by_gvid = {};
        const nodes_by_name = {};
        (layout.objects || []).forEach(o => {
            if (!o.pos) return;                                                 // clusters have no pos
            const node = { name: o.name, y: Number(o.pos.split(',')[1]), height: parseFloat(o.height) * 72 };
            nodes_by_gvid[o._gvid] = node;
            nodes_by_name[o.name] = node;
        });

        const ports_by_node = {};                                               // node name => ports in current order
        dot.split('\n').forEach(line => {
            const m = line.match(node_regex);
            if (m) ports_by_node[m[1]] = [...line.matchAll(row_regex)].map(r => r[1]);
        });

        // vertical position of an edge endpoint, approximated by the row of the port in the node (y grows upwards in Graphviz)
        const endpoint_y = (name, port) => {
            const node  = nodes_by_name[name];
            const ports = ports_by_node[name] || [];
            const index = port ? ports.indexOf(port) : -1;
            if (index < 0) return node.y;
            return node.y + node.height / 2 - node.height * (index + 1.5) / (ports.length + 1);
        };

        const connected_y = {};                                                 // "node:port" => y positions of connected endpoints
        (layout.edges || []).forEach(e => {
            const tail = nodes_by_gvid[e.tail], head = nodes_by_gvid[e.head];
            if (!tail || !head || tail.name === head.name) return;
            if (e.tailport) (connected_y[tail.name + ':' + e.tailport] ??= []).push(endpoint_y(head.name, e.headport));
            if (e.headport) (connected_y[head.name + ':' + e.headport] ??= []).push(endpoint_y(tail.name, e.tailport));
        });

        dot = dot.split('\n').map(line => {
            const m = line.match(node_regex);
            if (!m || (ports_by_node[m[1]] || []).length < 2) return line;
            const rows = [...line.matchAll(row_regex)].map((r, i) => {
                const ys = connected_y[m[1] + ':' + r[1]];
                return { text: r[0], index: i, y: ys ? ys.reduce((a, b) => a + b, 0) / ys.length : null };
            });
            const sorted = rows.filter(r => r.y !== null).sort((a, b) => b.y - a.y || a.index - b.index)
                .concat(rows.filter(r => r.y === null));                        // rows without connection stay at the end
            let i = 0;
            return line.replace(row_regex, () => sorted[i++].text);
        }).join('\n');
    }
    return dot;
}

/**
 * Render the Hamburger menu
 * @param div_id ID of the inner span with the Hamburger menu
 * @param event the payload of the onclick event
 * @param items the command entries as object in String format for use in contextMenu
 *        {:name, :caption, :hint, :icon_class, :icon_style, :action (JS-function) }
 *        Add separator like this: { name: :separator }
 */
function render_command_array_menu(div_id, event, items){
    // Replace the LINEFFED etc. aliases, it was used to workaround mismatches with escaping between ruby and JS
    items = items
        .replaceAll("-LINEFEED-", "\\n")
        .replaceAll("-SINGLEQUOTE-", "&#39;")
        .replaceAll("-BACKTICK-", "`")
    ;

    // Parentheses force the parser to read the contents as an expression, so {…} becomes an object literal instead of a code block
    let items_obj;
    try {
        items_obj = eval("(" + items + ")");
    } catch(e) {
        let msg = "Error converting string to object: " + e.message + "\n" + items;
        console.error(msg);
        alert(msg);
    }

    // Activate the context menu
    jQuery('#'+div_id).parent().contextMenu({
        selector: "#"+div_id,
        items: items_obj
    });

    jQuery("#"+div_id).trigger("contextmenu", event);   // call the context menu
    return false;
}


