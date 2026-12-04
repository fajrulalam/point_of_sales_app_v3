import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:point_of_sales_app_v3/Classes/Menu.dart';
import 'package:point_of_sales_app_v3/Services/InventoryService.dart';

class MenuGridWidget extends StatelessWidget {
  final List<MenuObject> menuObjectList;
  final Function(MenuObject) onMenuTap;

  const MenuGridWidget({
    Key? key,
    required this.menuObjectList,
    required this.onMenuTap,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: InventoryService(),
      builder: (context, _) => _buildGrid(context),
    );
  }

  Widget _buildGrid(BuildContext context) {
    final hasPortraitImage =
        menuObjectList.any((m) => m.imageAspectRatio == '3:4');
    final gridAspectRatio = hasPortraitImage ? 0.6 : 0.8;
    final inventory = InventoryService();
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);

    return GridView.builder(
      itemCount: menuObjectList.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: MediaQuery.of(context).size.width ~/ 240,
        mainAxisSpacing: 8.0,
        crossAxisSpacing: 8.0,
        childAspectRatio: gridAspectRatio,
      ),
      itemBuilder: (BuildContext context, int index) {
        final menu = menuObjectList[index];
        final isPortrait = menu.imageAspectRatio == '3:4';
        final imgHeight = isPortrait ? 147.0 : 110.0;
        const imgWidth = 110.0;

        final availability =
            inventory.checkCachedOrderAvailability(menu, const [], 1);
        final hasWarning = availability.hasWarning;
        final servings = inventory.getMaxServings(menu.ingredients);
        final stockColor = switch (servings) {
          null => Colors.grey.shade600,
          <= 0 => Colors.red,
          <= 5 => Colors.orange,
          _ => Colors.green,
        };

        return Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: hasWarning ? Colors.orange.shade300 : Colors.grey.shade300,
              width: hasWarning ? 2 : 1,
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => onMenuTap(menu),
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                children: [
                  Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (menu.imagePath != 'tidak ada')
                          SizedBox(
                            height: imgHeight,
                            width: imgWidth,
                            child: Image(
                              image: ResizeImage(
                                CachedNetworkImageProvider(menu.imagePath),
                                width: (imgWidth * pixelRatio).ceil(),
                                height: (imgHeight * pixelRatio).ceil(),
                                policy: ResizeImagePolicy.fit,
                              ),
                              fit: BoxFit.contain,
                            ),
                          ),
                        const SizedBox(height: 8),
                        Flexible(
                          child: Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 8.0),
                            child: Text(
                              menu.namaMenu,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontFamily: 'Montserrat',
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (menu.ingredients.isNotEmpty)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Tooltip(
                        message: hasWarning
                            ? availability.message
                            : servings == null
                                ? 'Stok belum tersedia'
                                : 'Stok: $servings',
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: stockColor,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.inventory_2,
                                  size: 12, color: Colors.white),
                              const SizedBox(width: 4),
                              Text(
                                servings?.toString() ?? '—',
                                style: GoogleFonts.poppins(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
