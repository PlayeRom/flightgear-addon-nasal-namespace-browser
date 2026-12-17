#
# NasalNamespaceBrowser Add-on for FlightGear
#
# Written and developer by Roman Ludwicki (PlayeRom, SP-ROM)
#
# Copyright (C) 2025 Roman Ludwicki
#
# NasalNamespaceBrowser is an Open Source project and it is licensed
# under the GNU Public License v3 (GPLv3)
#

#
# NasalBrowser dialog class.
#
var NasalBrowserDialog = {
    #
    # Constants:
    #
    PADDING: 10,
    ROW_HEIGHT_ESTIMATE: 30,
    CHUNK_SIZE: 30,
    CHUNK_INTERVAL: 0.05,

    #
    # Constructor.
    #
    # @return hash
    #
    new: func {
        var title = g_VersionChecker.isNewVersion()
            ? sprintf("Nasal Namespace Browser v.%s (new version %s is available)", g_Addon.version.str(), g_VersionChecker.getNewVersion())
            : sprintf("Nasal Namespace Browser v.%s", g_Addon.version.str());

        var obj = {
            parents: [
                NasalBrowserDialog,
                TransientDialog.new(
                    width : 700,
                    height: 750,
                    title : title,
                    resize: true,
                    onResize: func { obj._updateBreadcrumb(); },
                ),
            ],
        };

        obj._filters = Filters.new(Callback.new(obj._updateFilters, obj));
        obj._nsCollection = NsCollection.new(obj._filters);
        obj._nsPath = NsPath.new();
        obj._widgets = WidgetCollection.new();

        var scrollMargins = {
            left  : 0,
            top   : 0,
            right : 2,
            bottom: 2,
        };

        obj._scrollArea = ScrollAreaHelper.create(obj._group, scrollMargins);
        obj._scrollContent = ScrollAreaHelper.getContent(
            context: obj._scrollArea,
        );

        obj._widgetScroll = WidgetHelper.new(obj._scrollContent);
        obj._widgetGroup = WidgetHelper.new(obj._group);

        obj._vbox.setContentsMargins(me.PADDING, me.PADDING, 0, 0);
        obj._vbox.addItem(obj._drawTopBar());
        obj._vbox.addSpacing(me.PADDING);
        obj._vbox.addItem(obj._scrollArea, 1); # 2nd param = stretch

        obj._scrollLayout = canvas.VBoxLayout.new();

        obj._scrollArea.setLayout(obj._scrollLayout);

        obj._alreadyDisplayed = false;
        obj._prevChildrenSize = 0;
        obj._chunkTimer = Timer.singleShot(me.CHUNK_INTERVAL, obj, obj._displayNamespaces);
        obj._pendingChildren = nil;
        obj._pendingIndex = 0;
        obj._pendingScrollPos = nil;

        obj._keyActions();

        return obj;
    },

    #
    # Destructor.
    #
    # @return void
    # @override TransientDialog
    #
    del: func {
        me._stopChunkTimer();
        me._filters.del();

        call(TransientDialog.del, [], me);
    },

    #
    # Callback function called when filters or options are changed.
    #
    # @return void
    #
    _updateFilters: func() {
        me._scheduleDisplayNamespaces();
    },

    #
    # @return ghost  Canvas layout.
    #
    _drawTopBar: func {
        me._backBtn = me._widgetGroup.getButton("<", 28, func me._handleBackButton())
            .setEnabled(false);

        var refreshBtn = me._widgetGroup.getButton("Refresh", func me._scheduleDisplayNamespaces());

        var filtersBtn = me._widgetGroup.getButton("Filters...", func g_FiltersDialog.show());

        var inputSearch = me._widgetGroup.getLineEdit("", 200, func(e) me._searchKey(e.detail.text))
            .setPlaceholder("Search...");

        me._loadingLabel = me._widgetGroup.getLabel("Loading...");

        var hBoxCtrl = canvas.HBoxLayout.new();
        hBoxCtrl.addItem(me._backBtn);
        hBoxCtrl.addItem(refreshBtn);
        hBoxCtrl.addItem(filtersBtn);
        hBoxCtrl.addItem(inputSearch);
        hBoxCtrl.addItem(me._loadingLabel);
        hBoxCtrl.addStretch(1);

        me._breadcrumbGroup = me._group.createChild("group");
        me._widgetBreadcrumb = WidgetHelper.new(me._breadcrumbGroup);

        me._breadcrumbBox = canvas.HBoxLayout.new();
        me._breadcrumbBox.setSpacing(0);
        me._breadcrumbBox.setContentsMargins(0, 0, 0, 0);

        me._updateBreadcrumb();

        var vBox = canvas.VBoxLayout.new();
        vBox.addItem(hBoxCtrl);
        vBox.addItem(me._breadcrumbBox);

        return vBox;
    },

    #
    # Rebuild breadcrumb buttons from current path, trimming oldest segments if wider than window.
    #
    # @return void
    #
    _updateBreadcrumb: func() {
        while (me._breadcrumbBox.count() > 0) {
            me._breadcrumbBox.takeAt(0);
        }

        me._breadcrumbGroup.removeAllChildren();

        var items = me._nsPath.getItems();
        var lastIndex = size(items) - 1;
        var maxWidth = (me.getInnerWidth() or me._width) - me.PADDING * 2;
        var startIndex = me._getBreadcrumbStartIndex(items, maxWidth);

        if (startIndex > 0) {
            var ellipsisBtn = me._widgetBreadcrumb.getButton("...", me._breadcrumbCallback(startIndex - 1))
                .setFixedSize(33, 24);
            me._breadcrumbBox.addItem(ellipsisBtn);
        }

        for (var i = startIndex; i <= lastIndex; i += 1) {
            var item = items[i];
            var prevType = i > 0 ? items[i - 1].type : nil;
            var text = prevType == "vector" ? "[" ~ item.name ~ "]" : item.name ~ "";
            var isLast = i == lastIndex;
            var btn = isLast
                ? me._widgetBreadcrumb.getButton(text).setEnabled(false)
                : me._widgetBreadcrumb.getButton(text, me._breadcrumbCallback(i));

            btn.setFixedSize(size(text) * 7 + 12, 24);
            me._breadcrumbBox.addItem(btn);
        }

        me._breadcrumbBox.addStretch(1);
    },

    #
    # Find first visible breadcrumb index that fits within maxWidth.
    #
    # @param  vector  items
    # @param  double  maxWidth
    # @return int
    #
    _getBreadcrumbStartIndex: func(items, maxWidth) {
        var lastIndex = size(items) - 1;
        var usedWidth = 0;
        var ellipsisReserve = 33; # "..." button width
        var startIndex = lastIndex;

        for (var i = lastIndex; i >= 0; i -= 1) {
            var prevType = i > 0 ? items[i - 1].type : nil;
            var text = prevType == "vector" ? "[" ~ items[i].name ~ "]" : items[i].name ~ "";
            var itemWidth = size(text) * 7 + 12;

            var limit = i > 0
                ? maxWidth - ellipsisReserve
                : maxWidth;

            if (i < lastIndex and usedWidth + itemWidth > limit) {
                break;
            }

            usedWidth += itemWidth;
            startIndex = i;
        }

        return startIndex;
    },

    #
    # @param  int  index
    # @return func
    #
    _breadcrumbCallback: func(index) {
        return func me._goToBreadcrumb(index);
    },

    #
    # Jump directly to selected breadcrumb node.
    #
    # @param  int  index
    # @return void
    #
    _goToBreadcrumb: func(index) {
        var prev = me._nsCollection.jumpToHistory(index);

        me._nsPath.truncate(index);

        if (!me._nsCollection.getHistorySize()) {
            me._backBtn.setEnabled(false);
        }

        me._updateBreadcrumb();

        me._scheduleDisplayNamespaces(prev);
    },

    #
    # @return void
    #
    _handleBackButton: func() {
        var prev = me._nsCollection.popHistory();

        if (me._nsCollection.getHistorySize()) {
            me._nsPath.pop();
        } else {
            me._nsPath.reset();
            me._backBtn.setEnabled(false);
        }

        me._updateBreadcrumb();

        me._scheduleDisplayNamespaces(prev);
    },

    #
    # @param  string  search  Text to search.
    # @return void
    #
    _searchKey: func(search) {
        var posY = me._widgets.searchTextInLabel(search);
        if (posY != nil) {
            var scale = ScrollAreaHelper.getScrollHeightScale(me._scrollArea);
            me._scrollArea.vertScrollBarTo(posY * scale);
        }
    },

    #
    # Clear list, show "Loading..." immediately, and schedule _displayNamespaces on next frame.
    #
    # @param  hash|nil  pendingScrollPos  Optional scroll position to restore.
    # @return void
    #
    _scheduleDisplayNamespaces: func(pendingScrollPos = nil) {
        me._stopChunkTimer();
        me._pendingScrollPos = pendingScrollPos;
        me._widgets.resetFoundColor();
        me._setLoadingText();
        me._scrollContent.setVisible(false);

        me._chunkTimer = Timer.singleShot(me.CHUNK_INTERVAL, me, func {
            me._displayNamespaces(me._pendingScrollPos);
        });
    },

    #
    # Display current namespaces list.
    #
    # @param  hash|nil  pendingScrollPos  Optional scroll position to restore after all chunks are loaded.
    # @return void
    #
    _displayNamespaces: func(pendingScrollPos = nil) {
        Profiler.start("_displayNamespaces");

        me._stopChunkTimer();
        me._pendingScrollPos = pendingScrollPos;
        me._widgets.resetFoundColor();

        var children = me._nsCollection.getSortedChildren();
        var childrenSize = size(children);
        var initialCount = me._getInitialChunkSize(pendingScrollPos);
        var firstBatchEnd = childrenSize < initialCount ? childrenSize : initialCount;

        me._handleScrollLayoutStretch(func {
            var widgetsSize = me._widgets.size();
            var loopSize = me._prevChildrenSize > firstBatchEnd ? me._prevChildrenSize : firstBatchEnd;

            for (var i = 0; i < loopSize; i += 1) {
                if (i < firstBatchEnd) {
                    var child = children[i];
                    me._displayItem(i, widgetsSize, child.key, child.value);
                    continue;
                }

                # Hide rest of previously visible widgets
                me._widgets.hideItem(i);
            }

            me._prevChildrenSize = firstBatchEnd;
        });

        if (firstBatchEnd < childrenSize) {
            me._setLoadingText(firstBatchEnd, childrenSize);
            me._pendingChildren = children;
            me._pendingIndex = firstBatchEnd;
            me._chunkTimer = Timer.make(me.CHUNK_INTERVAL, me, me._processNextChunk);
            me._chunkTimer.start();
        } else {
            me._clearLoadingText();
        }

        me._scrollArea.update();

        if (me._pendingScrollPos != nil) {
            me._applyPendingScrollPos();
        } else {
            me._scrollArea.scrollTo(0, 0);
        }

        me._scrollContent.setVisible(true);

        Profiler.stop();
    },

    #
    # Calculate initial chunk size based on current window height and target scroll position.
    #
    # @param  hash|nil  pendingScrollPos
    # @return int
    #
    _getInitialChunkSize: func(pendingScrollPos = nil) {
        var height = me.getInnerHeight() or me._height;
        var scrollY = pendingScrollPos != nil ? pendingScrollPos.scrollY : 0;
        var visibleRows = int((scrollY + height) / me.ROW_HEIGHT_ESTIMATE) + 5;
        return visibleRows > me.CHUNK_SIZE ? visibleRows : me.CHUNK_SIZE;
    },

    #
    # Render next chunk of namespaces items.
    #
    # @return void
    #
    _processNextChunk: func() {
        if (me._pendingChildren == nil) {
            me._stopChunkTimer();
            return;
        }

        var childrenSize = size(me._pendingChildren);
        var end = me._pendingIndex + me.CHUNK_SIZE;
        if (end > childrenSize) {
            end = childrenSize;
        }

        me._handleScrollLayoutStretch(func {
            var widgetsSize = me._widgets.size();

            for (var i = me._pendingIndex; i < end; i += 1) {
                var child = me._pendingChildren[i];
                me._displayItem(i, widgetsSize, child.key, child.value);
            }

            me._prevChildrenSize = end;
        });

        me._pendingIndex = end;

        me._scrollArea.update();

        if (me._pendingIndex >= childrenSize) {
            me._stopChunkTimer();
            me._clearLoadingText();
        } else {
            me._setLoadingText(end, childrenSize);
        }
    },

    #
    # Set loading label text.
    #
    # @param  int|nil  loaded
    # @param  int|nil  total
    # @return void
    #
    _setLoadingText: func(loaded = nil, total = nil) {
        if (loaded == nil or total == nil) {
            me._loadingLabel.setText("Loading...");
            return;
        }

        me._loadingLabel.setText(sprintf("Loading... (%d/%d)", loaded, total));
    },

    #
    # Clear loading label text.
    #
    # @return void
    #
    _clearLoadingText: func() {
        me._loadingLabel.setText("");
    },

    #
    # Stop chunk timer and clear pending state.
    #
    # @return void
    #
    _stopChunkTimer: func() {
        if (me._chunkTimer != nil) {
            me._chunkTimer.stop();
            me._chunkTimer = nil;
        }

        me._pendingChildren = nil;
        me._pendingIndex = 0;
    },

    #
    # Restore scroll position if pending.
    #
    # @return void
    #
    _applyPendingScrollPos: func() {
        if (me._pendingScrollPos != nil) {
            me._scrollArea.scrollTo(me._pendingScrollPos.scrollX, me._pendingScrollPos.scrollY);
            me._pendingScrollPos = nil;
        }
    },

    #
    # Handle adding/removing stretch at the end of scroll layout.
    #
    # @param  func  callback
    # @return void
    #
    _handleScrollLayoutStretch: func(callback) {
        if (me._alreadyDisplayed) {
            var lastIndex = me._scrollLayout.count() - 1;
            me._scrollLayout.takeAt(lastIndex); # remove last stretch
        }

        me._alreadyDisplayed = true;

        callback();

        me._scrollLayout.addStretch(1);
    },

    #
    # @param  int  index
    # @param  int  widgetsSize
    # @param  int|string  id  Index of vector or key name of hash.
    # @param  hash|vector|scalar|func|ghost|nil  value
    # @return void
    #
    _displayItem: func(index, widgetsSize, id, value) {
        var isClickable = isvec(value) or ishash(value);
        var isBtnEnable = isClickable and size(value);
        var labelText = me._getText(id, value);

        if (index < widgetsSize) {
            # Modify existing widgets
            me._widgets.updateItem(index, labelText, id, value, isClickable, isBtnEnable);
            return;
        }

        # Add new widgets
        var label = me._widgetScroll.getLabel(labelText);
        var button = me._widgetScroll.getButton(">")
            .setVisible(isClickable)
            .setEnabled(isBtnEnable)
            .setFixedSize(26, 26)
            .listen("clicked", me._clickedCallback(index));

        var hBox = canvas.HBoxLayout.new();
        hBox.addItem(label);
        hBox.addItem(button);
        hBox.addStretch(1);

        me._widgets.addItem(hBox, id, value, isClickable, isBtnEnable);

        me._scrollLayout.addItem(hBox);
    },

    #
    # @param  int  index
    # @return func
    #
    _clickedCallback: func(index) {
        return func me._goToNamespace(index);
    },

    #
    # Handle click ">" button.
    #
    # @param  int  index
    # @return void
    #
    _goToNamespace: func(index) {
        var (childId, childValue) = me._widgets.getChildData(index);

        me._nsCollection.pushHistory(
            scrollPos: me._scrollArea._content_pos,
            newItems: childValue,
        );

        me._backBtn.setEnabled(true);

        me._nsPath.push(childId, typeof(childValue));

        me._updateBreadcrumb();

        me._scheduleDisplayNamespaces();
    },

    #
    # Get namespace label text.
    #
    # @param  int|string  id  Index of vector or key name of hash.
    # @param  scalar|hash|vector|ghost|func|nil  value
    # @return string
    #
    _getText: func(id, value) {
        var type = typeof(value);

        if (type == 'scalar') {
            return id ~ " = " ~ me._printScalarValue(value);
        }

        if (type == 'hash')   {
            var val = "";
            if (isa(value, props.Node)) {
                val = value.getValue();
                val = val == nil
                    ? ", props.Node value = nil"
                    : ", props.Node value = " ~ val;
            }

            return id ~ " = {}" ~ val ~ " (keys: " ~ size(value) ~ ")";
        }

        if (type == 'vector') {
            return id ~ " = [] (items: " ~ size(value) ~ ")";
        }

        if (type == 'ghost')  {
            return id ~ " = <ghost " ~ ghosttype(value) ~ ">";
        }

        if (type == 'nil')    {
            return id ~ " = nil";
        }

        return id ~ " = <" ~ type ~ ">"; # func
    },

    #
    # Return string value with quotes.
    #
    # @param  int|string|double  value
    # @return string
    #
    _printScalarValue: func(value) {
        if (isstr(value)) {
            return '"' ~ value ~ '"';
        }

        return value;
    },

    #
    # Handle keydown listener for window.
    #
    # @return void
    #
    _keyActions: func() {
        me._window.addEventListener("keydown", func(event) {
               if (event.key == "Up"     or event.key == "Down")     me._handleScrollKey(true,  event.key == "Up");
            elsif (event.key == "PageUp" or event.key == "PageDown") me._handleScrollKey(false, event.key == "PageUp");
        });
    },

    #
    # @param  bool  isArrow  If true then arrow up/down keys, otherwise page up/down keys.
    # @param  bool  isUp  If true then dy must be converted to negative.
    # @return void
    #
    _handleScrollKey: func(isArrow, isUp) {
        var dy = ScrollAreaHelper.getScrollPageHeight(me._scrollArea);

        if (isArrow) {
            dy /= 20;
        }

        if (isUp) {
            dy = -dy;
        }

        me._scrollArea.vertScrollBarBy(dy);
    },
};
